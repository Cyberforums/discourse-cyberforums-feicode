# frozen_string_literal: true

module ::CyberforumsFeicode
  # Handles Forgejo `release` webhook events (action == "published").
  # Skips drafts/prereleases, enforces private category guard (3/23/56),
  # deduplicates via TopicCustomField `feicode_release_key`, and rewrites
  # asset download URLs to `downloads.feicode.com`.
  module ReleaseHandler
    MAX_BODY_CHARS = 1800

    module_function

    def handle(payload)
      return { status: "ignored", reason: "invalid_payload" } unless payload.is_a?(Hash)
      return { status: "ignored", reason: "unsupported_action" } unless payload["action"].to_s == "published"

      release = payload["release"]
      repo = payload["repository"]
      return { status: "ignored", reason: "missing_release_or_repo" } unless release.is_a?(Hash) && repo.is_a?(Hash)
      return { status: "ignored", reason: "draft_or_prerelease" } if release["draft"] == true || release["prerelease"] == true

      full_name = repo["full_name"].to_s.strip
      tag_name = Config.strip_emoji(release["tag_name"].to_s.strip)
      return { status: "ignored", reason: "missing_repo_or_tag" } if full_name.empty? || tag_name.empty?

      category_id = Config.category_id_for_repo(full_name)
      if category_id.nil? || !Config.public_category?(category_id)
        return { status: "ignored", reason: "unmapped_or_private_category", repo: full_name }
      end

      release_key = "#{full_name}:#{tag_name}"
      if duplicate_release?(release_key)
        return { status: "skipped", reason: "duplicate", release_key: release_key }
      end

      topic_payload = build_topic_payload(full_name: full_name, release: release, category_id: category_id)
      post = ::PostCreator.create!(
        ::Discourse.system_user,
        title: topic_payload[:title],
        raw: topic_payload[:raw],
        category: topic_payload[:category],
        tags: topic_payload[:tags],
        skip_validations: true,
      )

      topic = post.topic
      record_release_key(topic, release_key)

      {
        status: "created",
        topic_id: topic.id,
        post_id: post.id,
        category_id: category_id,
        release_key: release_key,
      }
    end

    def build_topic_payload(full_name:, release:, category_id:)
      repo_short = Config.strip_emoji(full_name.split("/", 2).last.to_s)
      tag_name = Config.strip_emoji(release["tag_name"].to_s.strip)
      release_name = Config.strip_emoji(release["name"].to_s.strip)
      published_date = release["published_at"].to_s[0, 10]
      published_date = "今日" unless published_date && published_date.length == 10

      html_url = release["html_url"].to_s.strip
      html_url = "#{Config.base_url}/#{full_name}/releases/tag/#{tag_name}" if html_url.empty?

      summary = Config.truncate_text(release["body"].to_s, max_chars: MAX_BODY_CHARS)
      summary = "本次发布未附带更新说明，请前往下方 FeiCode 发布页查看详情。" if summary.empty?

      assets = extract_accelerated_assets(release["assets"])

      lines = [
        "仓库 `#{full_name}` 已发布正式版本 **#{tag_name}**。",
        "",
        "### 版本信息",
        "- 仓库：`#{full_name}`",
        "- 版本号：`#{tag_name}`",
      ]
      lines << "- 版本名称：#{release_name}" if !release_name.empty? && release_name != tag_name
      lines << "- 发布日期：#{published_date}"
      lines << "- 发布页面：#{html_url}"

      unless assets.empty?
        lines << ""
        lines << "### 国内加速下载"
        assets.each do |asset|
          lines << "- [#{asset[:name]}](#{asset[:url]})"
        end
      end

      lines << ""
      lines << "### 更新摘要"
      lines << ""
      lines << summary
      lines << ""
      lines << "---"
      lines << "如在升级或使用过程中遇到问题，请直接在本板块发帖反馈，并注明版本号与运行环境。"

      {
        title: Config.strip_emoji("#{repo_short} #{tag_name} 版本发布"),
        raw: Config.strip_emoji(lines.join("\n")),
        category: category_id,
        tags: [Config::RELEASE_TAG],
      }
    end

    def extract_accelerated_assets(raw_assets)
      items = Array(raw_assets).select { |a| a.is_a?(Hash) && a["name"] && a["browser_download_url"] }
      primary = items.reject { |a| a["name"].to_s.end_with?(".sha256") }
      chosen = (primary.empty? ? items : primary).first(8)

      chosen.map do |asset|
        name = Config.strip_emoji(asset["name"].to_s.strip)
        url = Config.rewrite_download_url(asset["browser_download_url"].to_s)
        next if name.empty? || url.empty?

        { name: name, url: url }
      end.compact
    end

    def duplicate_release?(release_key)
      ::TopicCustomField.exists?(name: Config::CUSTOM_FIELD_RELEASE_KEY, value: release_key)
    end

    def record_release_key(topic, release_key)
      ::TopicCustomField.create!(
        topic_id: topic.id,
        name: Config::CUSTOM_FIELD_RELEASE_KEY,
        value: release_key,
      )
    end
  end
end
