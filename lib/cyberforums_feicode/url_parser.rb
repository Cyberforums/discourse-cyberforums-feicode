# frozen_string_literal: true

require "uri"
require "cgi"

module ::CyberforumsFeicode
  # Strictly parses and validates FeiCode URLs for Onebox rendering.
  # Defends against SSRF, host spoofing, userinfo tricks, path traversal,
  # and unsupported routes.
  module UrlParser
    SEGMENT_RE = /\A[A-Za-z0-9][A-Za-z0-9_.-]{0,99}\z/.freeze
    DIGITS_RE = /\A\d{1,10}\z/.freeze
    TAG_RE = /\A[A-Za-z0-9._+\-]{1,120}\z/.freeze
    REF_RE = /\A[A-Za-z0-9._\/\-]{1,120}\z/.freeze
    LINE_FRAGMENT_RE = /\AL(\d{1,6})(?:-L(\d{1,6}))?\z/.freeze

    RESERVED_OWNERS = %w[
      api
      admin
      assets
      attachments
      avatars
      explore
      issues
      login
      logout
      milestones
      notifications
      org
      pulls
      repo
      robots.txt
      sitemap.xml
      user
      .well-known
    ].freeze

    MAX_BLOB_LINES = 30

    ParsedUrl = Struct.new(
      :kind,
      :url,
      :owner,
      :repo,
      :number,
      :tag,
      :ref,
      :file_path,
      :start_line,
      :end_line,
      keyword_init: true,
    ) do
      def full_name
        "#{owner}/#{repo}"
      end
    end

    module_function

    def parse(raw_url)
      str = raw_url.to_s.strip
      return nil if str.empty? || str.length > 2048
      return nil if str.match?(/[\x00-\x1F\s]/)

      uri = URI.parse(str)
      return nil unless valid_origin?(uri)

      path = uri.path.to_s
      return nil if path.include?("\\") || path.downcase.include?("%2e") || path.downcase.include?("%2f")

      segments = path.split("/").reject(&:empty?)
      return nil if segments.length < 2
      return nil if segments.any? { |s| s == "." || s == ".." }

      owner = segments[0]
      repo = segments[1]
      return nil unless valid_owner_repo?(owner, repo)

      canonical_url = uri.to_s

      case segments.length
      when 2
        return ParsedUrl.new(kind: :repo, url: canonical_url, owner: owner, repo: repo)
      when 4
        section = segments[2]
        target = segments[3]
        if section == "issues" && DIGITS_RE.match?(target)
          return ParsedUrl.new(kind: :issue, url: canonical_url, owner: owner, repo: repo, number: target.to_i)
        elsif section == "pulls" && DIGITS_RE.match?(target)
          return ParsedUrl.new(kind: :pull, url: canonical_url, owner: owner, repo: repo, number: target.to_i)
        end
      when 5
        if segments[2] == "releases" && segments[3] == "tag"
          decoded_tag = CGI.unescape(segments[4])
          if TAG_RE.match?(decoded_tag) && !decoded_tag.include?("..")
            return ParsedUrl.new(kind: :release, url: canonical_url, owner: owner, repo: repo, tag: decoded_tag)
          end
        end
      end

      # Code blob: /<owner>/<repo>/src/branch/<ref>/<path...> with optional #L<start>(-L<end>)
      if segments.length >= 6 && segments[2] == "src" && segments[3] == "branch"
        ref = CGI.unescape(segments[4])
        file_segments = segments[5..-1].map { |seg| CGI.unescape(seg) }
        return nil unless valid_ref?(ref)
        return nil if file_segments.any? { |seg| seg.empty? || seg == "." || seg == ".." || seg.include?("/") || seg.include?("\\") }

        start_line, end_line = parse_line_fragment(uri.fragment)
        return ParsedUrl.new(
          kind: :blob,
          url: canonical_url,
          owner: owner,
          repo: repo,
          ref: ref,
          file_path: file_segments.join("/"),
          start_line: start_line,
          end_line: end_line,
        )
      end

      nil
    rescue URI::InvalidURIError
      nil
    end

    def valid_origin?(uri)
      return false unless uri.is_a?(URI::HTTPS)
      return false unless uri.userinfo.nil?
      return false if uri.host.nil? || uri.host.empty?

      expected = Config.base_uri
      return false unless uri.host.downcase == expected.host.downcase
      return false unless uri.port == expected.port

      true
    end

    def valid_owner_repo?(owner, repo)
      return false unless SEGMENT_RE.match?(owner) && SEGMENT_RE.match?(repo)
      return false if RESERVED_OWNERS.include?(owner.downcase)
      return false if repo.end_with?(".git")

      true
    end

    def valid_ref?(ref)
      REF_RE.match?(ref) && !ref.include?("..") && !ref.start_with?("/") && !ref.end_with?("/")
    end

    def parse_line_fragment(fragment)
      return [nil, nil] if fragment.nil? || fragment.empty?

      m = LINE_FRAGMENT_RE.match(fragment)
      return [nil, nil] unless m

      s = m[1].to_i
      e = m[2] ? m[2].to_i : s
      return [nil, nil] if s <= 0

      e = s if e < s
      e = [e, s + MAX_BLOB_LINES - 1].min
      [s, e]
    end
  end
end
