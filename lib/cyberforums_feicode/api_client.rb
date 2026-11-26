# frozen_string_literal: true

require "cgi"
require "json"
require "net/http"
require "uri"

module ::CyberforumsFeicode
  # Direct HTTPS client for FeiCode (Forgejo) API v1.
  # - Bypasses system HTTP/HTTPS proxy explicitly so local proxy hiccups never break FeiCode calls.
  # - Enforces origin pinning to Config.base_uri (SSRF protection) and never follows redirects.
  # - Public GET requests NEVER send Authorization headers so private repos cannot leak.
  module ApiClient
    OPEN_TIMEOUT = 2
    READ_TIMEOUT = 4
    WRITE_TIMEOUT = 8
    MAX_RESPONSE_BYTES = 524_288 # 512 KiB
    USER_AGENT = "discourse-cyberforums-feicode/0.2.0"
    CHECKSUM_EXTS = %w[.sha256 .sha512 .md5 .asc .sig].freeze

    class << self
      # Optional test hook: proc/lambda receiving (method, uri, headers, body, timeout)
      # and returning [status_code_int, response_body_string].
      attr_accessor :http_adapter

      def get_public_json(api_path, timeout: READ_TIMEOUT)
        uri = build_api_uri(api_path)
        return nil unless uri

        headers = {
          "Accept" => "application/json",
          "User-Agent" => USER_AGENT,
        }

        status, body = perform_request(:get, uri, headers: headers, timeout: timeout)
        return nil unless status == 200 && body && !body.empty?

        JSON.parse(body)
      rescue JSON::ParserError, StandardError
        nil
      end

      def fetch_repo_info(owner, repo, timeout: READ_TIMEOUT)
        o = owner.to_s.strip
        r = repo.to_s.strip
        return nil unless UrlParser.valid_owner_repo?(o, r)

        data = get_public_json("/api/v1/repos/#{o}/#{r}", timeout: timeout)
        return nil unless data.is_a?(Hash) && data["full_name"] && data["private"] != true

        data
      end

      def fetch_latest_release(owner, repo, timeout: READ_TIMEOUT)
        o = owner.to_s.strip
        r = repo.to_s.strip
        return nil unless UrlParser.valid_owner_repo?(o, r)

        releases = get_public_json("/api/v1/repos/#{o}/#{r}/releases?limit=10", timeout: timeout)
        return nil unless releases.is_a?(Array)

        latest = releases.find do |rel|
          rel.is_a?(Hash) &&
            !rel["tag_name"].to_s.strip.empty? &&
            rel["draft"] != true &&
            rel["prerelease"] != true
        end
        return nil unless latest

        tag_name = Config.strip_emoji(latest["tag_name"].to_s.strip)
        return nil if tag_name.empty?

        rel_name = Config.strip_emoji(latest["name"].to_s.strip)
        rel_name = tag_name if rel_name.empty?

        published_at = latest["published_at"].to_s.strip
        published_at = latest["created_at"].to_s.strip if published_at.empty?

        raw_html_url = latest["html_url"].to_s.strip
        html_url =
          if raw_html_url.start_with?("https://", "http://")
            raw_html_url
          else
            "#{Config.base_url}/#{o}/#{r}/releases/tag/#{CGI.escape(tag_name)}"
          end

        primary_asset = select_primary_asset(latest["assets"])
        download_url = nil
        asset_name = nil
        asset_size = nil

        if primary_asset
          rewritten = Config.rewrite_download_url(primary_asset["browser_download_url"].to_s)
          download_url = rewritten unless rewritten.empty?
          cleaned_asset = Config.strip_emoji(primary_asset["name"].to_s.strip)
          asset_name = cleaned_asset unless cleaned_asset.empty?
          raw_size = primary_asset["size"].to_i
          asset_size = raw_size if raw_size > 0
        end

        {
          tag_name: tag_name,
          name: rel_name,
          published_at: published_at,
          html_url: html_url,
          download_url: download_url,
          asset_name: asset_name,
          asset_size: asset_size,
        }
      end

      def select_primary_asset(raw_assets)
        items = Array(raw_assets).select do |a|
          a.is_a?(Hash) && !a["name"].to_s.strip.empty? && !a["browser_download_url"].to_s.strip.empty?
        end
        return nil if items.empty?

        primary = items.reject do |a|
          lower = a["name"].to_s.strip.downcase
          CHECKSUM_EXTS.any? { |ext| lower.end_with?(ext) }
        end
        (primary.empty? ? items : primary).first
      end

      def create_issue(owner:, repo:, title:, body:, token: Config.api_token, timeout: WRITE_TIMEOUT)
        return { ok: false, error: "missing_token" } if token.to_s.strip.empty?
        unless UrlParser::SEGMENT_RE.match?(owner.to_s) && UrlParser::SEGMENT_RE.match?(repo.to_s)
          return { ok: false, error: "invalid_repo" }
        end

        uri = build_api_uri("/api/v1/repos/#{owner}/#{repo}/issues")
        return { ok: false, error: "invalid_api_uri" } unless uri

        payload = JSON.generate(
          "title" => Config.strip_emoji(title.to_s),
          "body" => Config.strip_emoji(body.to_s),
        )
        headers = {
          "Accept" => "application/json",
          "Content-Type" => "application/json",
          "Authorization" => "token #{token.to_s.strip}",
          "User-Agent" => USER_AGENT,
        }

        status, resp_body = perform_request(:post, uri, headers: headers, body: payload, timeout: timeout)
        unless status == 200 || status == 201
          return { ok: false, error: "http_#{status}" }
        end

        parsed = JSON.parse(resp_body.to_s)
        {
          ok: true,
          number: parsed["number"],
          html_url: parsed["html_url"].to_s,
          title: parsed["title"].to_s,
        }
      rescue JSON::ParserError
        { ok: false, error: "invalid_json_response" }
      rescue StandardError => e
        { ok: false, error: e.class.name }
      end

      def build_api_uri(api_path)
        path = api_path.to_s
        return nil unless path.start_with?("/api/v1/")
        return nil if path.include?("..") || path.include?("\\") || path.match?(/[\x00-\x1F\s]/)

        base = Config.base_uri
        uri = URI.parse("#{Config.normalize_origin(base)}#{path}")
        return nil unless uri.is_a?(URI::HTTPS)
        return nil unless uri.host.downcase == base.host.downcase && uri.port == base.port

        uri
      rescue URI::InvalidURIError
        nil
      end

      private

      def perform_request(method, uri, headers:, body: nil, timeout: READ_TIMEOUT)
        if http_adapter
          return http_adapter.call(method, uri, headers, body, timeout)
        end

        # Explicit nil proxy host/port guarantees direct connection to FeiCode.
        http = Net::HTTP.new(uri.host, uri.port, nil, nil)
        http.use_ssl = true
        http.open_timeout = [OPEN_TIMEOUT, timeout].min
        http.read_timeout = timeout
        http.write_timeout = timeout if http.respond_to?(:write_timeout=)

        req =
          case method
          when :get
            Net::HTTP::Get.new(uri.request_uri, headers)
          when :post
            r = Net::HTTP::Post.new(uri.request_uri, headers)
            r.body = body
            r
          else
            raise ArgumentError, "Unsupported HTTP method: #{method}"
          end

        response = http.request(req)
        code = response.code.to_i
        raw_body = response.body.to_s
        return [0, ""] if raw_body.bytesize > MAX_RESPONSE_BYTES

        [code, raw_body]
      end
    end
  end
end
