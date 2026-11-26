# frozen_string_literal: true

module ::CyberforumsFeicode
  # Layer 2B: Listens to `topic_tags_changed`. When a public topic receives the
  # configured sync tag (default `sync-to-feicode`), creates a linked FeiCode issue
  # in the category's default repository with a backlink to the topic, records
  # `feicode_issue_url` for idempotency, and posts a concise reply on the topic.
  module IssueCreator
    MAX_EXCERPT_CHARS = 2400

    module_function

    def on_topic_tags_changed(topic, *args)
      return { status: "skipped", reason: "disabled" } unless Config.enabled?
      return { status: "skipped", reason: "missing_token" } if Config.api_token.empty?
      return { status: "skipped", reason: "private_or_restricted" } unless Config.public_topic?(topic)

      sync_tag = Config.sync_tag.downcase
      new_tags = extract_new_tag_names(topic, args)
      return { status: "skipped", reason: "sync_tag_absent" } unless new_tags.any? { |t| t.downcase == sync_tag }

      if already_synced?(topic)
        return { status: "skipped", reason: "already_synced" }
      end

      full_name = Config.default_repo_for_category(topic.category_id)
      return { status: "skipped", reason: "unmapped_category" } unless full_name

      owner, repo = full_name.split("/", 2)
      issue_title = build_issue_title(topic)
      issue_body = build_issue_body(topic)

      result = ApiClient.create_issue(
        owner: owner,
        repo: repo,
        title: issue_title,
        body: issue_body,
      )
      return { status: "error", error: result[:error] } unless result[:ok]

      issue_url = result[:html_url].to_s.strip
      issue_url = "#{Config.base_url}/#{full_name}/issues/#{result[:number]}" if issue_url.empty?

      record_issue_url(topic, issue_url)
      post_sync_reply!(topic, full_name: full_name, number: result[:number], issue_url: issue_url)

      {
        status: "created",
        topic_id: topic.id,
        repo: full_name,
        issue_number: result[:number],
        issue_url: issue_url,
      }
    end

    def extract_new_tag_names(topic, args)
      first = args[0]
      if first.is_a?(Hash)
        tags = first[:new_tag_names] || first["new_tag_names"]
        return Array(tags).map(&:to_s) unless tags.nil?
      elsif args.length >= 2 && args[1].is_a?(Array)
        return args[1].map(&:to_s)
      end

      if topic.respond_to?(:tags) && topic.tags
        topic.tags.map { |t| t.respond_to?(:name) ? t.name.to_s : t.to_s }
      else
        []
      end
    end

    def already_synced?(topic)
      return true if ::TopicCustomField.exists?(topic_id: topic.id, name: Config::CUSTOM_FIELD_ISSUE_URL)

      if topic.respond_to?(:custom_fields) && topic.custom_fields.is_a?(Hash)
        val = topic.custom_fields[Config::CUSTOM_FIELD_ISSUE_URL].to_s.strip
        return true unless val.empty?
      end

      false
    end

    def build_issue_title(topic)
      clean = Config.strip_emoji(topic.title.to_s)
      "[赛博论坛 ##{topic.id}] #{clean}"
    end

    def build_issue_body(topic)
      base = defined?(::Discourse) && ::Discourse.respond_to?(:base_url) ? ::Discourse.base_url.to_s.chomp("/") : "https://meta.cyberforums.com"
      topic_url = "#{base}/t/-/#{topic.id}"
      author = topic.respond_to?(:user) && topic.user ? topic.user.username.to_s : "unknown"
      cat_name = topic.respond_to?(:category) && topic.category ? Config.strip_emoji(topic.category.name.to_s) : topic.category_id.to_s
      first_raw = topic.respond_to?(:first_post) && topic.first_post ? topic.first_post.raw.to_s : ""
      excerpt = Config.truncate_text(first_raw, max_chars: MAX_EXCERPT_CHARS)

      lines = [
        "由赛博论坛公开话题自动同步创建。",
        "",
        "- 来源话题：#{topic_url}",
        "- 回流标记：`cyberforums##{topic.id}`",
        "- 发起用户：`@#{author}`",
        "- 所属板块：#{cat_name}",
      ]

      unless excerpt.empty?
        lines << ""
        lines << "### 话题正文摘要"
        lines << ""
        lines << excerpt
      end

      Config.strip_emoji(lines.join("\n"))
    end

    def record_issue_url(topic, issue_url)
      ::TopicCustomField.create!(
        topic_id: topic.id,
        name: Config::CUSTOM_FIELD_ISSUE_URL,
        value: issue_url,
      )
    end

    def post_sync_reply!(topic, full_name:, number:, issue_url:)
      lines = [
        "本话题已同步至 FeiCode 研发跟踪：",
        "",
        "- 仓库：`#{full_name}`",
        "- 工单：##{number}",
        "- 链接：#{issue_url}",
      ]

      ::PostCreator.create!(
        ::Discourse.system_user,
        topic_id: topic.id,
        raw: Config.strip_emoji(lines.join("\n")),
        skip_validations: true,
      )
    end
  end
end
