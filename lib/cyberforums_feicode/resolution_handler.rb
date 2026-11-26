# frozen_string_literal: true

require "json"
require "uri"

module ::CyberforumsFeicode
  # Handles Forgejo `issues` (closed) and `pull_request` (closed + merged) webhooks.
  # Extracts referenced Cyberforums topic IDs, guards private categories (3/23/56),
  # switches status tags to `status-resolved`, triggers Boards sync, posts a concise
  # Chinese resolution reply, and optionally closes the topic.
  module ResolutionHandler
    SHORTHAND_REF_RE = /(?:^|[^A-Za-z0-9_])cyberforums#(\d{1,10})(?![0-9])/i.freeze
    DEFAULT_FORUM_HOST = "meta.cyberforums.com"

    module_function

    def handle(event_name, payload)
      return { status: "ignored", reason: "invalid_payload" } unless payload.is_a?(Hash)

      info = extract_event_info(event_name, payload)
      return { status: "ignored", reason: "event_not_applicable" } unless info

      topic_ids = extract_topic_ids_from_payload(event_name, payload)
      return { status: "ignored", reason: "no_topic_references" } if topic_ids.empty?

      resolved = []
      skipped = []

      topic_ids.each do |tid|
        outcome = resolve_topic(tid, info)
        if outcome[:status] == "resolved"
          resolved << outcome
        else
          skipped << outcome
        end
      end

      {
        status: "processed",
        ref_key: info[:ref_key],
        resolved: resolved,
        skipped: skipped,
      }
    end

    def extract_topic_ids_from_payload(event_name, payload)
      return [] unless payload.is_a?(Hash)

      chunks = []
      issue = payload["issue"]
      pr = payload["pull_request"]

      if issue.is_a?(Hash)
        chunks << issue["title"]
        chunks << issue["body"]
        if issue["pull_request"].is_a?(Hash)
          chunks << issue["pull_request"]["title"]
          chunks << issue["pull_request"]["body"]
          chunks << issue["pull_request"]["description"]
        end
      end

      if pr.is_a?(Hash)
        chunks << pr["title"]
        chunks << pr["body"]
        chunks << pr["description"]
        chunks << pr["merge_commit_message"]
        if pr["commits"].is_a?(Array)
          pr["commits"].each { |c| chunks << c["message"] if c.is_a?(Hash) }
        end
      end

      if payload["commits"].is_a?(Array)
        payload["commits"].each { |c| chunks << c["message"] if c.is_a?(Hash) }
      end

      if payload["review"].is_a?(Hash)
        chunks << payload["review"]["body"]
      end

      combined = chunks.map(&:to_s).reject(&:empty?).join("\n")
      extract_topic_ids(combined)
    end

    def extract_event_info(event_name, payload)
      action = payload["action"].to_s
      return nil unless action == "closed"

      full_name = payload.dig("repository", "full_name").to_s.strip
      return nil if full_name.empty?

      case event_name.to_s
      when "issues"
        issue = payload["issue"]
        return nil unless issue.is_a?(Hash)

        number = issue["number"].to_i
        return nil if number <= 0

        {
          kind: "issue",
          full_name: full_name,
          number: number,
          ref_key: "issue:#{full_name}##{number}",
          title: issue["title"].to_s,
          body: issue["body"].to_s,
          html_url: issue["html_url"].to_s.strip.empty? ? "#{Config.base_url}/#{full_name}/issues/#{number}" : issue["html_url"].to_s.strip,
        }
      when "pull_request"
        pr = payload["pull_request"]
        return nil unless pr.is_a?(Hash) && pr["merged"] == true

        number = (pr["number"] || payload["number"]).to_i
        return nil if number <= 0

        {
          kind: "pr",
          full_name: full_name,
          number: number,
          ref_key: "pr:#{full_name}##{number}",
          title: pr["title"].to_s,
          body: pr["body"].to_s,
          html_url: pr["html_url"].to_s.strip.empty? ? "#{Config.base_url}/#{full_name}/pulls/#{number}" : pr["html_url"].to_s.strip,
        }
      else
        nil
      end
    end

    def extract_topic_ids(text)
      str = text.to_s
      return [] if str.empty?

      ids = []
      hosts = forum_hosts
      host_pattern = hosts.map { |h| Regexp.escape(h) }.join("|")
      url_re = %r{
        https?://(?:#{host_pattern})/t/
        (?:
          (\d{1,10})(?:/\d+)? |
          [^/\s?#]+/(\d{1,10})(?:/\d+)?
        )
        (?=[/?#\s)\]>`"'，。：:;,.）】【》]|$)
      }ix

      str.scan(url_re) do |direct_id, slug_id|
        tid = (direct_id || slug_id).to_i
        ids << tid if tid > 0
      end
      str.scan(SHORTHAND_REF_RE) { |match| ids << match[0].to_i }

      ids.select { |id| id > 0 }.uniq
    end

    def forum_hosts
      hosts = [DEFAULT_FORUM_HOST]
      if defined?(::Discourse) && ::Discourse.respond_to?(:base_url)
        begin
          uri = URI.parse(::Discourse.base_url.to_s)
          hosts << uri.host.downcase if uri.host && !uri.host.empty?
        rescue URI::InvalidURIError
          # ignore
        end
      end
      hosts.uniq
    end

    def resolve_topic(topic_id, info)
      topic = ::Topic.find_by(id: topic_id)
      return { topic_id: topic_id, status: "skipped", reason: "not_found" } unless topic
      return { topic_id: topic_id, status: "skipped", reason: "private_or_restricted" } unless Config.public_topic?(topic)

      existing_refs = load_resolved_refs(topic)
      if existing_refs.include?(info[:ref_key])
        return { topic_id: topic_id, status: "skipped", reason: "duplicate" }
      end

      update_topic_tags!(topic)
      sync_boards(topic)
      post_resolution_reply!(topic, info)
      save_resolved_refs(topic, existing_refs + [info[:ref_key]])
      auto_close_topic!(topic) if Config.auto_close_on_resolve?

      { topic_id: topic_id, status: "resolved", ref_key: info[:ref_key] }
    end

    def update_topic_tags!(topic)
      current_tags =
        if topic.respond_to?(:tags) && topic.tags
          topic.tags.map { |t| t.respond_to?(:name) ? t.name.to_s : t.to_s }
        else
          []
        end

      conflicting = Config::CONFLICTING_STATUS_TAGS
      next_tags = current_tags.reject { |name| conflicting.include?(name.downcase) }
      next_tags << Config::RESOLVED_STATUS_TAG unless next_tags.any? { |n| n.downcase == Config::RESOLVED_STATUS_TAG }

      guardian = ::Guardian.new(::Discourse.system_user)
      ::DiscourseTagging.tag_topic_by_names(topic, guardian, next_tags)
    end

    def sync_boards(topic)
      return unless defined?(::Boards::TopicSync) && ::Boards::TopicSync.respond_to?(:sync_topic)

      ::Boards::TopicSync.sync_topic(topic)
    end

    def post_resolution_reply!(topic, info)
      action_desc =
        if info[:kind] == "pr"
          "关联的 FeiCode 合并请求已合并"
        else
          "关联的 FeiCode 工单已关闭"
        end

      clean_title = Config.strip_emoji(info[:title])
      lines = [
        "#{action_desc}，本话题状态已更新为 `#{Config::RESOLVED_STATUS_TAG}`。",
        "",
        "- 仓库：`#{info[:full_name]}`",
        "- 记录：##{info[:number]} #{clean_title}",
        "- 链接：#{info[:html_url]}",
      ]

      ::PostCreator.create!(
        ::Discourse.system_user,
        topic_id: topic.id,
        raw: Config.strip_emoji(lines.join("\n")),
        skip_validations: true,
      )
    end

    def auto_close_topic!(topic)
      return if topic.respond_to?(:closed?) && topic.closed?

      topic.update_status("closed", true, ::Discourse.system_user)
    end

    def load_resolved_refs(topic)
      field = ::TopicCustomField.find_by(topic_id: topic.id, name: Config::CUSTOM_FIELD_RESOLVED_REFS)
      raw = field ? field.value.to_s.strip : ""
      return [] if raw.empty?

      parsed = JSON.parse(raw)
      parsed.is_a?(Array) ? parsed.map(&:to_s) : []
    rescue JSON::ParserError
      raw.split(",").map(&:strip).reject(&:empty?)
    end

    def save_resolved_refs(topic, refs)
      serialized = JSON.generate(refs.uniq.last(100))
      field = ::TopicCustomField.find_by(topic_id: topic.id, name: Config::CUSTOM_FIELD_RESOLVED_REFS)
      if field
        field.update!(value: serialized)
      else
        ::TopicCustomField.create!(
          topic_id: topic.id,
          name: Config::CUSTOM_FIELD_RESOLVED_REFS,
          value: serialized,
        )
      end
    end
  end
end
