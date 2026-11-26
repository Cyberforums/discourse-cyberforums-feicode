# frozen_string_literal: true

require "base64"
require "cgi"
require "digest"
require "erb"

module ::CyberforumsFeicode
  module OneboxRenderer
    CACHE_TTL_SECONDS = 300
    MAX_BLOB_BYTES = 65_536
    DEFAULT_BLOB_PREVIEW_LINES = 20
    DEFAULT_MATCH_RE = %r{\Ahttps://feicode\.com/[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*(?:/(?:issues/\d+|pulls/\d+|releases/tag/[^/\s?#]+|src/branch/.+))?/?(?:#L\d+(?:-L\d+)?)?\z}.freeze

    module_function

    def render(raw_url)
      return nil unless Config.onebox_active?

      parsed = UrlParser.parse(raw_url)
      return nil unless parsed

      cached = cache_read(parsed.url)
      return cached unless cached.nil?

      html = build_html(parsed)
      cache_write(parsed.url, html) if html && !html.empty?
      html
    end

    def build_html(parsed)
      case parsed.kind
      when :repo
        render_repo(parsed)
      when :issue
        render_issue_or_pull(parsed, kind: :issue)
      when :pull
        render_issue_or_pull(parsed, kind: :pull)
      when :release
        render_release(parsed)
      when :blob
        render_blob(parsed)
      else
        nil
      end
    end

    def render_repo(parsed)
      repo = ApiClient.get_public_json("/api/v1/repos/#{parsed.owner}/#{parsed.repo}")
      return nil unless repo.is_a?(Hash) && repo["private"] != true && repo["full_name"]

      tags = ApiClient.get_public_json("/api/v1/repos/#{parsed.owner}/#{parsed.repo}/tags?limit=1")
      latest_tag = tags.is_a?(Array) && tags.first.is_a?(Hash) ? tags.first["name"].to_s.strip : ""

      full_name = Config.strip_emoji(repo["full_name"].to_s)
      desc = Config.truncate_text(repo["description"].to_s, max_chars: 220)
      lang = Config.strip_emoji(repo["language"].to_s.strip)
      stars = repo["stars_count"].to_i
      forks = repo["forks_count"].to_i
      href = safe_href(repo["html_url"].to_s, fallback: parsed.url)

      meta_items = []
      meta_items << %(<span class="cf-fc-meta-item">语言：#{h(lang)}</span>) unless lang.empty?
      meta_items << %(<span class="cf-fc-meta-item">Star：#{stars}</span>)
      meta_items << %(<span class="cf-fc-meta-item">Fork：#{forks}</span>) if forks > 0
      meta_items << %(<span class="cf-fc-meta-item cf-fc-tag">最新标签：#{h(Config.strip_emoji(latest_tag))}</span>) unless latest_tag.empty?

      desc_html = desc.empty? ? "" : %(<p class="cf-fc-desc">#{h(desc)}</p>)

      <<~HTML.strip
        <aside class="onebox cf-feicode-onebox cf-feicode-repo">
          <header class="source cf-fc-header">
            <span class="cf-fc-brand">FeiCode</span>
            <a class="cf-fc-repo-link" href="#{h(href)}" target="_blank" rel="noopener nofollow ugc">#{h(full_name)}</a>
          </header>
          <article class="onebox-body cf-fc-body">
            #{desc_html}
            <div class="cf-fc-meta">#{meta_items.join}</div>
          </article>
        </aside>
      HTML
    end

    def render_issue_or_pull(parsed, kind:)
      endpoint =
        if kind == :pull
          "/api/v1/repos/#{parsed.owner}/#{parsed.repo}/pulls/#{parsed.number}"
        else
          "/api/v1/repos/#{parsed.owner}/#{parsed.repo}/issues/#{parsed.number}"
        end

      item = ApiClient.get_public_json(endpoint)
      return nil unless item.is_a?(Hash) && item["title"]
      return nil if item.dig("base", "repo", "private") == true || item.dig("repository", "private") == true

      merged = item["merged"] == true || item.dig("pull_request", "merged") == true
      state_raw = item["state"].to_s.downcase
      badge_class, badge_label =
        if merged
          ["cf-fc-badge--merged", "已合并"]
        elsif state_raw == "closed"
          ["cf-fc-badge--closed", "已关闭"]
        else
          ["cf-fc-badge--open", "开启中"]
        end

      kind_label = (kind == :pull || item["pull_request"]) ? "PR" : "Issue"
      title = Config.strip_emoji(item["title"].to_s)
      excerpt = Config.truncate_text(item["body"].to_s, max_chars: 200)
      author = Config.strip_emoji(item.dig("user", "login").to_s)
      href = safe_href(item["html_url"].to_s, fallback: parsed.url)

      labels = Array(item["labels"]).first(4).map do |lbl|
        name = lbl.is_a?(Hash) ? Config.strip_emoji(lbl["name"].to_s) : ""
        name.empty? ? nil : %(<span class="cf-fc-label">#{h(name)}</span>)
      end.compact

      meta_parts = []
      meta_parts << %(<span class="cf-fc-meta-item">#{h(kind_label)} ##{parsed.number}</span>)
      meta_parts << %(<span class="cf-fc-meta-item">作者：#{h(author)}</span>) unless author.empty?
      meta_parts.concat(labels)

      excerpt_html = excerpt.empty? ? "" : %(<p class="cf-fc-desc">#{h(excerpt)}</p>)

      <<~HTML.strip
        <aside class="onebox cf-feicode-onebox cf-feicode-#{kind}">
          <header class="source cf-fc-header">
            <span class="cf-fc-brand">FeiCode</span>
            <span class="cf-fc-repo-name">#{h(parsed.full_name)}</span>
            <span class="cf-fc-badge #{badge_class}">#{badge_label}</span>
          </header>
          <article class="onebox-body cf-fc-body">
            <h3 class="cf-fc-title"><a href="#{h(href)}" target="_blank" rel="noopener nofollow ugc">#{h(title)}</a></h3>
            #{excerpt_html}
            <div class="cf-fc-meta">#{meta_parts.join}</div>
          </article>
        </aside>
      HTML
    end

    def render_release(parsed)
      encoded_tag = CGI.escape(parsed.tag)
      rel = ApiClient.get_public_json("/api/v1/repos/#{parsed.owner}/#{parsed.repo}/releases/tags/#{encoded_tag}")
      return nil unless rel.is_a?(Hash) && rel["tag_name"]
      return nil if rel["draft"] == true

      tag_name = Config.strip_emoji(rel["tag_name"].to_s)
      title = Config.strip_emoji(rel["name"].to_s.strip)
      title = "#{parsed.repo} #{tag_name}" if title.empty?
      published_date = rel["published_at"].to_s[0, 10]
      excerpt = Config.truncate_text(rel["body"].to_s, max_chars: 220)
      href = safe_href(rel["html_url"].to_s, fallback: parsed.url)

      raw_assets = Array(rel["assets"]).select { |a| a.is_a?(Hash) && a["name"] && a["browser_download_url"] }
      primary_assets = raw_assets.reject { |a| a["name"].to_s.end_with?(".sha256") }
      chosen_assets = (primary_assets.empty? ? raw_assets : primary_assets).first(4)

      assets_html =
        if chosen_assets.empty?
          ""
        else
          links = chosen_assets.map do |asset|
            aname = Config.strip_emoji(asset["name"].to_s)
            accel_url = safe_href(Config.rewrite_download_url(asset["browser_download_url"].to_s), fallback: href)
            %(<a class="cf-fc-asset-link" href="#{h(accel_url)}" target="_blank" rel="noopener nofollow ugc">#{h(aname)}</a>)
          end
          %(<div class="cf-fc-assets"><span class="cf-fc-assets-label">加速下载：</span>#{links.join}</div>)
        end

      meta_parts = [%(<span class="cf-fc-meta-item cf-fc-tag">版本：#{h(tag_name)}</span>)]
      meta_parts << %(<span class="cf-fc-meta-item">发布于：#{h(published_date)}</span>) if published_date && published_date.length == 10
      meta_parts << %(<span class="cf-fc-badge cf-fc-badge--closed">预发布</span>) if rel["prerelease"] == true

      excerpt_html = excerpt.empty? ? "" : %(<p class="cf-fc-desc">#{h(excerpt)}</p>)

      <<~HTML.strip
        <aside class="onebox cf-feicode-onebox cf-feicode-release">
          <header class="source cf-fc-header">
            <span class="cf-fc-brand">FeiCode</span>
            <span class="cf-fc-repo-name">#{h(parsed.full_name)}</span>
            <span class="cf-fc-badge cf-fc-badge--open">Release</span>
          </header>
          <article class="onebox-body cf-fc-body">
            <h3 class="cf-fc-title"><a href="#{h(href)}" target="_blank" rel="noopener nofollow ugc">#{h(title)}</a></h3>
            #{excerpt_html}
            #{assets_html}
            <div class="cf-fc-meta">#{meta_parts.join}</div>
          </article>
        </aside>
      HTML
    end

    def render_blob(parsed)
      encoded_path = parsed.file_path.split("/").map { |s| CGI.escape(s) }.join("/")
      encoded_ref = CGI.escape(parsed.ref)
      file = ApiClient.get_public_json("/api/v1/repos/#{parsed.owner}/#{parsed.repo}/contents/#{encoded_path}?ref=#{encoded_ref}")
      return nil unless file.is_a?(Hash) && file["type"] == "file" && file["encoding"] == "base64"
      return nil if file["size"].to_i > MAX_BLOB_BYTES

      decoded = Base64.decode64(file["content"].to_s)
      return nil if decoded.include?("\x00")

      text = decoded.force_encoding("UTF-8").encode("UTF-8", invalid: :replace, undef: :replace)
      all_lines = text.gsub(/\r\n?/, "\n").split("\n", -1)
      return nil if all_lines.empty?

      start_line = parsed.start_line || 1
      end_line = parsed.end_line || [all_lines.length, DEFAULT_BLOB_PREVIEW_LINES].min
      start_line = 1 if start_line < 1
      end_line = [end_line, all_lines.length, start_line + UrlParser::MAX_BLOB_LINES - 1].min
      return nil if start_line > all_lines.length

      rows = (start_line..end_line).map do |ln|
        line_text = all_lines[ln - 1].to_s
        %(<div class="cf-fc-code-row"><span class="cf-fc-ln">#{ln}</span><code class="cf-fc-src">#{h(line_text)}</code></div>)
      end

      range_label = start_line == end_line ? "L#{start_line}" : "L#{start_line}-L#{end_line}"
      href = safe_href(parsed.url, fallback: Config.base_url)

      <<~HTML.strip
        <aside class="onebox cf-feicode-onebox cf-feicode-blob">
          <header class="source cf-fc-header">
            <span class="cf-fc-brand">FeiCode</span>
            <a class="cf-fc-repo-link" href="#{h(href)}" target="_blank" rel="noopener nofollow ugc">#{h(parsed.full_name)} / #{h(parsed.file_path)}</a>
            <span class="cf-fc-meta-item cf-fc-tag">#{h(parsed.ref)} #{h(range_label)}</span>
          </header>
          <article class="onebox-body cf-fc-body">
            <div class="cf-fc-code">#{rows.join}</div>
          </article>
        </aside>
      HTML
    end

    def h(text)
      ERB::Util.html_escape(text.to_s)
    end

    def safe_href(url, fallback:)
      u = url.to_s.strip
      return u if u.start_with?("https://", "http://")

      fallback.to_s
    end

    def cache_key(url)
      "cf_feicode_onebox:v1:#{Digest::SHA256.hexdigest(url.to_s)}"
    end

    def cache_read(url)
      return nil unless defined?(::Rails) && ::Rails.respond_to?(:cache) && ::Rails.cache

      ::Rails.cache.read(cache_key(url))
    rescue StandardError
      nil
    end

    def cache_write(url, html)
      return unless defined?(::Rails) && ::Rails.respond_to?(:cache) && ::Rails.cache

      ::Rails.cache.write(cache_key(url), html, expires_in: CACHE_TTL_SECONDS)
    rescue StandardError
      nil
    end
  end
end

module ::Onebox
  module Engine
    class FeicodeOnebox
      include ::Onebox::Engine

      always_https if respond_to?(:always_https)
      matches_domain("feicode.com") if respond_to?(:matches_domain)
      matches_regexp(::CyberforumsFeicode::OneboxRenderer::DEFAULT_MATCH_RE) if respond_to?(:matches_regexp)

      def self.===(other)
        return false unless ::CyberforumsFeicode::Config.onebox_active?

        !::CyberforumsFeicode::UrlParser.parse(other.to_s).nil?
      end

      unless ::Onebox::Engine.instance_methods(false).include?(:initialize) ||
               ::Onebox::Engine.private_instance_methods(false).include?(:initialize)
        def initialize(url, _timeout = nil)
          @url = url.to_s
          @options = {}
        end
      end

      def to_html
        ::CyberforumsFeicode::OneboxRenderer.render(@url.to_s)
      end

      def placeholder_html
        to_html
      end
    end
  end
end
