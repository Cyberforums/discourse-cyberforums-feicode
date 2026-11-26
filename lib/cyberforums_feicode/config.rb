# frozen_string_literal: true

require "json"
require "uri"
require "ipaddr"

module ::CyberforumsFeicode
  module Config
    DEFAULT_BASE_URL = "https://feicode.com"
    DEFAULT_DOWNLOADS_BASE_URL = "https://downloads.feicode.com"
    DEFAULT_SYNC_TAG = "sync-to-feicode"
    DEFAULT_CATEGORY_BAR_CACHE_MINUTES = 10
    DEFAULT_LABEL_STATUS_MAP = {
      "planned" => "status-planned",
      "in-progress" => "status-in-progress",
      "waiting-user" => "status-waiting-user",
      "triage" => "status-triage",
    }.freeze
    STATUS_TAG_RE = /\Astatus-[a-z0-9-]{1,40}\z/.freeze

    # Hard-denied private categories (Manager=3, VM Collab=23, Shenshou=56).
    PRIVATE_CATEGORY_IDS = [3, 23, 56].freeze

    RELEASE_TAG = "changelog"
    RESOLVED_STATUS_TAG = "status-resolved"
    CONFLICTING_STATUS_TAGS = %w[
      status-triage
      status-planned
      status-in-progress
      status-waiting-user
    ].freeze

    CUSTOM_FIELD_RELEASE_KEY = "feicode_release_key"
    CUSTOM_FIELD_RESOLVED_REFS = "feicode_resolved_refs"
    CUSTOM_FIELD_ISSUE_URL = "feicode_issue_url"

    REPO_FULL_NAME_RE = /\A[A-Za-z0-9][A-Za-z0-9_.-]{0,99}\/[A-Za-z0-9][A-Za-z0-9_.-]{0,99}\z/.freeze

    # Comprehensive Unicode Emoji range matcher for strict zero-Emoji output.
    EMOJI_RE = Regexp.new(
      "[" \
      "\u{1F1E6}-\u{1F1FF}" \
      "\u{1F300}-\u{1F5FF}" \
      "\u{1F600}-\u{1F64F}" \
      "\u{1F680}-\u{1F6FF}" \
      "\u{1F700}-\u{1F77F}" \
      "\u{1F780}-\u{1F7FF}" \
      "\u{1F800}-\u{1F8FF}" \
      "\u{1F900}-\u{1F9FF}" \
      "\u{1FA00}-\u{1FA6F}" \
      "\u{1FA70}-\u{1FAFF}" \
      "\u{2600}-\u{26FF}" \
      "\u{2700}-\u{27BF}" \
      "\u{FE0F}\u{200D}" \
      "\u{23E9}-\u{23FA}" \
      "\u{2B50}\u{2B55}\u{231A}\u{231B}" \
      "\u{25AA}\u{25AB}\u{25FB}-\u{25FE}" \
      "\u{3030}\u{303D}\u{3297}\u{3299}" \
      "]+"
    ).freeze

    module_function

    def enabled?
      !!SiteSetting.try(:cyberforums_feicode_enabled)
    end

    def onebox_active?
      enabled? && !!SiteSetting.try(:cyberforums_feicode_onebox_enabled)
    end

    def category_bar_active?
      enabled? && !!SiteSetting.try(:cyberforums_feicode_category_bar_enabled)
    end

    def category_bar_cache_minutes
      raw = SiteSetting.try(:cyberforums_feicode_category_bar_cache_minutes).to_i
      return DEFAULT_CATEGORY_BAR_CACHE_MINUTES if raw <= 0

      [[raw, 1].max, 120].min
    end

    def label_status_map
      raw = SiteSetting.try(:cyberforums_feicode_label_status_map_json).to_s.strip
      parsed =
        if raw.empty?
          DEFAULT_LABEL_STATUS_MAP
        else
          JSON.parse(raw)
        end
      return {} unless parsed.is_a?(Hash)

      result = {}
      parsed.each do |k, v|
        label = k.to_s.strip.downcase
        tag = v.to_s.strip.downcase
        next if label.empty? || !STATUS_TAG_RE.match?(tag)
        next if tag == RESOLVED_STATUS_TAG

        result[label] = tag
      end
      result
    rescue JSON::ParserError
      DEFAULT_LABEL_STATUS_MAP.dup
    end

    def managed_status_tags(map = label_status_map)
      (CONFLICTING_STATUS_TAGS + map.values).map(&:downcase).uniq
    end

    def base_url
      raw = SiteSetting.try(:cyberforums_feicode_base_url).to_s.strip
      uri = parse_safe_https_uri(raw) || URI.parse(DEFAULT_BASE_URL)
      normalize_origin(uri)
    end

    def base_uri
      URI.parse(base_url)
    end

    def allowed_host
      base_uri.host.downcase
    end

    def downloads_base_url
      raw = SiteSetting.try(:cyberforums_feicode_downloads_base_url).to_s.strip
      uri = parse_safe_https_uri(raw) || URI.parse(DEFAULT_DOWNLOADS_BASE_URL)
      normalize_origin(uri)
    end

    def webhook_secret
      SiteSetting.try(:cyberforums_feicode_webhook_secret).to_s
    end

    def api_token
      SiteSetting.try(:cyberforums_feicode_api_token).to_s.strip
    end

    def sync_tag
      tag = SiteSetting.try(:cyberforums_feicode_sync_tag).to_s.strip
      tag.empty? ? DEFAULT_SYNC_TAG : tag
    end

    def auto_close_on_resolve?
      !!SiteSetting.try(:cyberforums_feicode_auto_close_on_resolve)
    end

    def repo_map
      raw = SiteSetting.try(:cyberforums_feicode_repo_map_json).to_s.strip
      return { "repos" => {}, "category_default_repos" => {} } if raw.empty?

      parsed = JSON.parse(raw)
      return { "repos" => {}, "category_default_repos" => {} } unless parsed.is_a?(Hash)

      repos = parsed["repos"].is_a?(Hash) ? parsed["repos"] : {}
      cat_repos = parsed["category_default_repos"].is_a?(Hash) ? parsed["category_default_repos"] : {}
      { "repos" => repos, "category_default_repos" => cat_repos }
    rescue JSON::ParserError
      { "repos" => {}, "category_default_repos" => {} }
    end

    def private_category_id?(category_id)
      cid = category_id.to_i
      cid <= 0 || PRIVATE_CATEGORY_IDS.include?(cid)
    end

    def category_id_for_repo(full_name)
      target = full_name.to_s.strip.downcase
      return nil if target.empty?

      repos = repo_map["repos"]
      matched_value = nil
      repos.each do |repo_key, cid|
        if repo_key.to_s.strip.downcase == target
          matched_value = cid
          break
        end
      end

      return nil if matched_value.nil?

      cid = matched_value.to_i
      return nil if private_category_id?(cid)

      cid
    end

    def default_repo_for_category(category_id)
      cid = category_id.to_i
      return nil if private_category_id?(cid)

      raw_repo = repo_map["category_default_repos"][cid.to_s].to_s.strip
      return nil unless REPO_FULL_NAME_RE.match?(raw_repo)

      raw_repo
    end

    def whitelisted_public_repos
      map = repo_map
      private_repos = {}
      public_repos = {}

      map["repos"].each do |repo_key, cid|
        name = repo_key.to_s.strip
        next unless REPO_FULL_NAME_RE.match?(name)

        if public_category?(cid)
          public_repos[name.downcase] ||= name
        else
          private_repos[name.downcase] = true
        end
      end

      map["category_default_repos"].each do |cid, repo_val|
        name = repo_val.to_s.strip
        next unless REPO_FULL_NAME_RE.match?(name)
        next unless public_category?(cid)
        next if private_repos[name.downcase]

        public_repos[name.downcase] ||= name
      end

      public_repos.reject! { |k, _| private_repos[k] }
      public_repos.values
    end

    def canonical_whitelisted_repo(full_name)
      target = full_name.to_s.strip
      return nil unless REPO_FULL_NAME_RE.match?(target)

      target_down = target.downcase
      whitelisted_public_repos.find { |r| r.downcase == target_down }
    end

    def public_repo_whitelisted?(full_name)
      !canonical_whitelisted_repo(full_name).nil?
    end

    def public_category?(category_id, category = nil)
      cid = category_id.to_i
      return false if private_category_id?(cid)

      cat = category
      cat = ::Category.find_by(id: cid) if cat.nil? && defined?(::Category) && ::Category.respond_to?(:find_by)
      return false if cat && cat.respond_to?(:read_restricted) && cat.read_restricted

      true
    end

    def public_topic?(topic)
      return false if topic.nil?
      return false if topic.respond_to?(:deleted_at) && !topic.deleted_at.nil?
      return false if topic.respond_to?(:trashed?) && topic.trashed?
      return false if topic.respond_to?(:archetype) && topic.archetype.to_s == "private_message"
      return false if topic.respond_to?(:private_message?) && topic.private_message?

      cid = topic.respond_to?(:category_id) ? topic.category_id : nil
      cat = topic.respond_to?(:category) ? topic.category : nil
      public_category?(cid, cat)
    end

    # Rewrites FeiCode /releases/download/ URLs to downloads.feicode.com.
    def rewrite_download_url(raw_url)
      url = raw_url.to_s.strip
      return "" if url.empty?

      if url.start_with?("/")
        return "#{downloads_base_url}#{url}" if url.include?("/releases/download/")
        return "#{base_url}#{url}"
      end

      uri = URI.parse(url)
      return "" unless %w[http https].include?(uri.scheme)

      if uri.host && uri.host.downcase == allowed_host && uri.path.to_s.include?("/releases/download/")
        rewritten = "#{downloads_base_url}#{uri.path}"
        rewritten += "?#{uri.query}" if uri.query && !uri.query.empty?
        return rewritten
      end

      url
    rescue URI::InvalidURIError
      ""
    end

    def strip_emoji(text)
      str = text.to_s
      return "" if str.empty?

      cleaned = str.gsub(EMOJI_RE, "")
      cleaned = cleaned.gsub(/[ \t]{2,}/, " ")
      cleaned = cleaned.gsub(/^[ \t]+(?=[-*#])/, "")
      cleaned.strip
    end

    def truncate_text(text, max_chars: 240)
      cleaned = strip_emoji(text.to_s).gsub(/\r\n?/, "\n").gsub(/\n{3,}/, "\n\n").strip
      return cleaned if cleaned.length <= max_chars

      "#{cleaned[0, max_chars - 1].rstrip}…"
    end

    def parse_safe_https_uri(raw)
      return nil if raw.nil? || raw.empty?

      uri = URI.parse(raw)
      return nil unless uri.scheme == "https"
      return nil if uri.host.nil? || uri.host.empty?
      return nil unless uri.userinfo.nil?
      return nil if unsafe_host?(uri.host)

      uri
    rescue URI::InvalidURIError
      nil
    end

    def unsafe_host?(host)
      h = host.to_s.downcase.sub(/\A\[(.*)\]\z/, '\1')
      return true if h.empty? || h == "localhost" || h.end_with?(".local", ".internal")

      begin
        ip = IPAddr.new(h)
        return true if ip.loopback? || ip.private? || ip.link_local?
        return true if h.start_with?("169.254.", "100.64.", "0.")
        # Reject raw IP addresses outright for FeiCode host settings (SSRF guard)
        true
      rescue IPAddr::InvalidAddressError
        false
      end
    end

    def normalize_origin(uri)
      port_part = uri.port && uri.port != 443 ? ":#{uri.port}" : ""
      "#{uri.scheme}://#{uri.host.downcase}#{port_part}"
    end
  end
end
