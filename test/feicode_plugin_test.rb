# frozen_string_literal: true

# Standalone Minitest suite for discourse-cyberforums-feicode.
# Exercises Layer 1 (Onebox + SSRF + XSS + Cache), Layer 2 & 3 (Webhook HMAC,
# Release sync with downloads.feicode.com rewriting, PR/Issue resolution &
# Boards sync, auto-close), Layer 2B (Forum -> FeiCode issue creation),
# controller auth/dispatch, and strict private category (3/23/56) isolation.

require "minitest/autorun"
require "base64"
require "json"

# Minimal ActiveSupport / Rails / Discourse shims for standalone execution
class Object
  def try(method_name, *args)
    respond_to?(method_name) ? public_send(method_name, *args) : nil
  end
end

class Integer
  def minutes
    self * 60
  end
end

module ActiveSupport
  module SecurityUtils
    def self.secure_compare(a, b)
      return false unless a.bytesize == b.bytesize

      l = a.unpack("C*")
      res = 0
      b.each_byte.with_index { |byte, i| res |= byte ^ l[i] }
      res == 0
    end
  end
end

class MemoryCache
  attr_reader :last_expires_in

  def initialize
    @store = {}
    @last_expires_in = nil
  end

  def read(key)
    @store[key]
  end

  def write(key, value, expires_in: nil)
    @last_expires_in = expires_in
    @store[key] = value
  end

  def fetch(key, expires_in: nil)
    return @store[key] if @store.key?(key)

    @last_expires_in = expires_in
    val = yield
    @store[key] = val unless val.nil?
    val
  end

  def clear
    @store.clear
    @last_expires_in = nil
  end
end

module PluginStore
  @data = {}

  class << self
    def reset!
      @data = {}
    end

    def get(plugin_name, key)
      val = @data[[plugin_name.to_s, key.to_s]]
      val.nil? ? nil : Marshal.load(Marshal.dump(val))
    end

    def set(plugin_name, key, value)
      @data[[plugin_name.to_s, key.to_s]] = Marshal.load(Marshal.dump(value))
    end

    def remove(plugin_name, key)
      @data.delete([plugin_name.to_s, key.to_s])
    end
  end
end

module Rails
  @cache = MemoryCache.new

  def self.cache
    @cache
  end

  class Engine
    def self.engine_name(*); end
    def self.isolate_namespace(*); end
  end
end

module Discourse
  class NotFound < StandardError; end

  UserStub = Struct.new(:id, :username)
  SYSTEM_USER = UserStub.new(-1, "system")
  @cache = MemoryCache.new

  def self.cache
    @cache
  end

  def self.base_url
    "https://meta.cyberforums.com"
  end

  def self.system_user
    SYSTEM_USER
  end
end

module SiteSetting
  class << self
    attr_accessor :cyberforums_feicode_enabled,
                  :cyberforums_feicode_base_url,
                  :cyberforums_feicode_downloads_base_url,
                  :cyberforums_feicode_webhook_secret,
                  :cyberforums_feicode_api_token,
                  :cyberforums_feicode_sync_tag,
                  :cyberforums_feicode_repo_map_json,
                  :cyberforums_feicode_auto_close_on_resolve,
                  :cyberforums_feicode_onebox_enabled,
                  :cyberforums_feicode_category_bar_enabled,
                  :cyberforums_feicode_category_bar_cache_minutes,
                  :cyberforums_feicode_label_status_map_json
  end
end

FakeTag = Struct.new(:name)
FakePost = Struct.new(:id, :topic_id, :topic, :raw, :user)
FakeCategory = Struct.new(:id, :name, :read_restricted) do
  def read_restricted?
    !!read_restricted
  end
end

class FakeTopic
  attr_accessor :id, :title, :slug, :category_id, :category, :tags, :archetype,
                :deleted_at, :visible, :created_at, :closed, :user, :first_post,
                :custom_fields, :status_updates

  def initialize(
    id:,
    title: "测试话题",
    slug: nil,
    category_id: 2,
    category: nil,
    tags: [],
    archetype: "regular",
    deleted_at: nil,
    visible: true,
    created_at: Time.now,
    closed: false,
    user: nil,
    first_post: nil
  )
    @id = id
    @title = title
    @slug = slug || "topic-#{id}"
    @category_id = category_id
    @category = category || Category.find_by(id: category_id)
    @tags = tags.map { |t| t.is_a?(FakeTag) ? t : FakeTag.new(t.to_s) }
    @archetype = archetype
    @deleted_at = deleted_at
    @visible = visible
    @created_at = created_at
    @closed = closed
    @user = user || Discourse::UserStub.new(10, "alice")
    @first_post = first_post || FakePost.new(id * 10, id, self, "这是问题复现步骤详情。", @user)
    @custom_fields = {}
    @status_updates = []
  end

  def relative_url
    "/t/#{@slug}/#{@id}"
  end

  def closed?
    !!@closed
  end

  def update_status(status, enabled, user)
    @closed = enabled if status == "closed"
    @status_updates << { status: status, enabled: enabled, user: user.username }
  end
end

class Category
  @records = {}

  class << self
    attr_accessor :records

    def reset!
      @records = {
        2 => FakeCategory.new(2, "文派产品", false),
        6 => FakeCategory.new(6, "MotuCloud", false),
        3 => FakeCategory.new(3, "Manager", true),
        23 => FakeCategory.new(23, "VM 协作", true),
        56 => FakeCategory.new(56, "神兽", true),
        99 => FakeCategory.new(99, "内部保密区", true),
      }
    end

    def find_by(id:)
      @records[id.to_i]
    end
  end
end

class TopicQueryRelation
  def initialize(topics)
    @topics = topics
  end

  def where(conditions)
    filtered = @topics.select do |t|
      conditions.all? do |k, v|
        if k == :tags && v.is_a?(Hash)
          t.tags.any? { |tag| tag.name.to_s == v[:name].to_s }
        elsif v.nil?
          t.public_send(k).nil?
        else
          t.public_send(k) == v
        end
      end
    end
    TopicQueryRelation.new(filtered)
  end

  def order(spec)
    col, dir = spec.first
    sorted = @topics.sort_by { |t| t.public_send(col) }
    sorted.reverse! if dir == :desc
    TopicQueryRelation.new(sorted)
  end

  def first
    @topics.first
  end
end

class Topic
  @records = {}

  class << self
    attr_accessor :records

    def reset!
      @records = {}
    end

    def register(topic)
      @records[topic.id] = topic
    end

    def find_by(id:)
      @records[id.to_i]
    end

    def joins(_assoc)
      TopicQueryRelation.new(@records.values)
    end
  end
end

class TopicCustomField
  Record = Struct.new(:topic_id, :name, :value) do
    def update!(attrs)
      self.value = attrs[:value] if attrs.key?(:value)
    end
  end

  @rows = []

  class << self
    attr_accessor :rows

    def reset!
      @rows = []
    end

    def exists?(conditions)
      !find_by(conditions).nil?
    end

    def find_by(conditions)
      @rows.find do |r|
        conditions.all? do |k, v|
          r.public_send(k).to_s == v.to_s
        end
      end
    end

    def create!(topic_id:, name:, value:)
      row = Record.new(topic_id.to_i, name.to_s, value.to_s)
      @rows << row
      topic = Topic.find_by(id: topic_id)
      topic.custom_fields[name.to_s] = value.to_s if topic
      row
    end
  end
end

class Guardian
  attr_reader :user
  attr_accessor :can_see_override

  def initialize(user = nil)
    @user = user
    @can_see_override = nil
  end

  def can_see?(obj)
    return @can_see_override unless @can_see_override.nil?
    return false if obj.respond_to?(:read_restricted?) && obj.read_restricted?

    true
  end
end

module DiscourseTagging
  @calls = []

  class << self
    attr_reader :calls

    def reset!
      @calls = []
    end

    def tag_topic_by_names(topic, guardian, tag_names)
      @calls << { topic_id: topic.id, user: guardian.user.username, tags: tag_names.dup }
      topic.tags = tag_names.map { |n| FakeTag.new(n.to_s) }
      true
    end
  end
end

module Boards
  module TopicSync
    @synced_topic_ids = []

    class << self
      attr_reader :synced_topic_ids

      def reset!
        @synced_topic_ids = []
      end

      def sync_topic(topic)
        @synced_topic_ids << topic.id
      end
    end
  end
end

module PostCreator
  @created = []
  @next_topic_id = 500
  @next_post_id = 5000

  class << self
    attr_reader :created

    def reset!
      @created = []
      @next_topic_id = 500
      @next_post_id = 5000
    end

    def create!(user, opts)
      @next_post_id += 1
      if opts[:topic_id]
        topic = Topic.find_by(id: opts[:topic_id])
      else
        @next_topic_id += 1
        topic = FakeTopic.new(
          id: @next_topic_id,
          title: opts[:title],
          category_id: opts[:category],
          tags: opts[:tags] || [],
          user: user,
        )
        Topic.register(topic)
      end

      post = FakePost.new(@next_post_id, topic.id, topic, opts[:raw], user)
      @created << { user: user.username, opts: opts, topic: topic, post: post }
      post
    end
  end
end

class ApplicationController
  def self.requires_plugin(*); end
  def self.requires_login(*); end
  def self.before_action(*); end
  def self.skip_before_action(*); end

  attr_accessor :request, :params, :guardian
  attr_reader :rendered

  def initialize
    @params = {}
    @guardian = Guardian.new(nil)
  end

  def render(json:, status: :ok)
    @rendered = { json: json, status: status }
  end
end

FakeRequest = Struct.new(:raw_post, :headers)

module CyberforumsFeicode
  PLUGIN_NAME = "discourse-cyberforums-feicode"
  VERSION = "0.2.0"
end

require_relative "../lib/cyberforums_feicode/config"
require_relative "../lib/cyberforums_feicode/url_parser"
require_relative "../lib/cyberforums_feicode/api_client"
require_relative "../lib/cyberforums_feicode/onebox_engine"
require_relative "../lib/cyberforums_feicode/webhook_verifier"
require_relative "../lib/cyberforums_feicode/webhook_log"
require_relative "../lib/cyberforums_feicode/release_handler"
require_relative "../lib/cyberforums_feicode/resolution_handler"
require_relative "../lib/cyberforums_feicode/label_sync_handler"
require_relative "../lib/cyberforums_feicode/issue_creator"
require_relative "../app/controllers/cyberforums_feicode/webhooks_controller"
require_relative "../app/controllers/cyberforums_feicode/category_releases_controller"
require_relative "../app/controllers/cyberforums_feicode/admin_controller"

class FeicodePluginTest < Minitest::Test
  def setup
    Rails.cache.clear
    Discourse.cache.clear
    PluginStore.reset!
    Category.reset!
    Topic.reset!
    TopicCustomField.reset!
    DiscourseTagging.reset!
    Boards::TopicSync.reset!
    PostCreator.reset!
    CyberforumsFeicode::ApiClient.http_adapter = nil

    SiteSetting.cyberforums_feicode_enabled = true
    SiteSetting.cyberforums_feicode_base_url = "https://feicode.com"
    SiteSetting.cyberforums_feicode_downloads_base_url = "https://downloads.feicode.com"
    SiteSetting.cyberforums_feicode_webhook_secret = "test-webhook-secret-2026"
    SiteSetting.cyberforums_feicode_api_token = "test-api-token-secret"
    SiteSetting.cyberforums_feicode_sync_tag = "sync-to-feicode"
    SiteSetting.cyberforums_feicode_repo_map_json = JSON.generate(
      "repos" => {
        "WenPai-org/wpsss" => 2,
        "WenPai-org/motucloud" => 6,
        "Internal/manager-repo" => 3,
        "Internal/vm-repo" => 23,
        "Internal/shenshou-repo" => 56,
        "Internal/restricted-repo" => 99,
      },
      "category_default_repos" => {
        "2" => "WenPai-org/wp-china-yes",
        "6" => "WenPai-org/motucloud",
        "3" => "Internal/manager-repo",
        "23" => "Internal/vm-repo",
        "56" => "Internal/shenshou-repo",
        "99" => "Internal/restricted-repo",
      },
    )
    SiteSetting.cyberforums_feicode_auto_close_on_resolve = false
    SiteSetting.cyberforums_feicode_onebox_enabled = true
    SiteSetting.cyberforums_feicode_category_bar_enabled = true
    SiteSetting.cyberforums_feicode_category_bar_cache_minutes = 10
    SiteSetting.cyberforums_feicode_label_status_map_json = JSON.generate(
      "planned" => "status-planned",
      "in-progress" => "status-in-progress",
      "waiting-user" => "status-waiting-user",
      "triage" => "status-triage",
    )
  end

  def teardown
    CyberforumsFeicode::ApiClient.http_adapter = nil
  end

  # =========================================================================
  # 1. Layer 1: Onebox URL matching, SSRF rejection, rendering, XSS, caching
  # =========================================================================

  def test_onebox_url_matching_positive_and_feature_flags
    engine = Onebox::Engine::FeicodeOnebox

    assert engine === "https://feicode.com/WenPai-org/wpsss"
    assert engine === "https://feicode.com/WenPai-org/wpsss/"
    assert engine === "https://feicode.com/WenPai-org/wpsss/issues/42"
    assert engine === "https://feicode.com/WenPai-org/wpsss/pulls/19"
    assert engine === "https://feicode.com/WenPai-org/wpsss/releases/tag/v1.4.0"
    assert engine === "https://feicode.com/WenPai-org/wpsss/src/branch/main/plugin.php#L10-L25"

    SiteSetting.cyberforums_feicode_onebox_enabled = false
    refute engine === "https://feicode.com/WenPai-org/wpsss"

    SiteSetting.cyberforums_feicode_onebox_enabled = true
    SiteSetting.cyberforums_feicode_enabled = false
    refute engine === "https://feicode.com/WenPai-org/wpsss"
  end

  def test_onebox_url_parser_blocks_ssrf_and_invalid_paths
    engine = Onebox::Engine::FeicodeOnebox

    bad_urls = [
      "http://feicode.com/WenPai-org/wpsss",
      "https://evil.com/WenPai-org/wpsss",
      "https://feicode.com.evil.com/WenPai-org/wpsss",
      "https://feicode.com@evil.com/WenPai-org/wpsss",
      "https://user:pass@feicode.com/WenPai-org/wpsss",
      "https://127.0.0.1/WenPai-org/wpsss",
      "https://169.254.169.254/latest/meta-data",
      "https://feicode.com/explore/repos",
      "https://feicode.com/user/login",
      "https://feicode.com/WenPai-org/wpsss/settings",
      "https://feicode.com/WenPai-org/wpsss/issues/notanumber",
      "https://feicode.com/WenPai-org/wpsss/src/branch/main/../../etc/passwd",
      "https://feicode.com/WenPai-org/wpsss/src/branch/main/%2e%2e/secret",
      "javascript:alert(1)",
    ]

    bad_urls.each do |u|
      refute(engine === u, "Expected Onebox to reject unsafe/unsupported URL: #{u}")
    end

    # Even if SiteSetting base_url is misconfigured to loopback/IP, Config falls back safely.
    SiteSetting.cyberforums_feicode_base_url = "https://127.0.0.1:8080"
    assert_equal "https://feicode.com", CyberforumsFeicode::Config.base_url
  end

  def test_onebox_repo_rendering_caches_and_never_sends_auth_header
    calls = 0
    seen_auth_headers = []

    CyberforumsFeicode::ApiClient.http_adapter = lambda do |_method, uri, headers, _body, _timeout|
      calls += 1
      seen_auth_headers << headers["Authorization"]
      if uri.path.end_with?("/tags")
        [200, JSON.generate([{ "name" => "v2.3.1" }])]
      else
        [200, JSON.generate(
          "full_name" => "WenPai-org/wpsss",
          "description" => "文派智储对象存储插件 <script>alert(1)</script> 🚀",
          "language" => "PHP",
          "stars_count" => 48,
          "forks_count" => 7,
          "private" => false,
          "html_url" => "https://feicode.com/WenPai-org/wpsss",
        )]
      end
    end

    onebox = Onebox::Engine::FeicodeOnebox.new("https://feicode.com/WenPai-org/wpsss")
    html = onebox.to_html

    refute_nil html
    assert_includes html, "cf-feicode-onebox"
    assert_includes html, "WenPai-org/wpsss"
    assert_includes html, "语言：PHP"
    assert_includes html, "Star：48"
    assert_includes html, "最新标签：v2.3.1"
    assert_includes html, "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute_includes html, "<script>"
    refute_includes html, "🚀"
    assert_equal [nil, nil], seen_auth_headers
    assert_equal 2, calls

    # Second render hits 5-minute Rails.cache without extra HTTP calls
    html2 = onebox.to_html
    assert_equal html, html2
    assert_equal 2, calls
  end

  def test_onebox_gracefully_returns_nil_for_private_repo_or_404
    CyberforumsFeicode::ApiClient.http_adapter = lambda do |_method, uri, _headers, _body, _timeout|
      if uri.path.include?("secret-repo")
        [200, JSON.generate("full_name" => "Org/secret-repo", "private" => true)]
      else
        [404, '{"message":"Not Found"}']
      end
    end

    assert_nil Onebox::Engine::FeicodeOnebox.new("https://feicode.com/Org/secret-repo").to_html
    assert_nil Onebox::Engine::FeicodeOnebox.new("https://feicode.com/Org/missing-repo").to_html
  end

  def test_onebox_issue_pr_release_and_blob_rendering_with_xss_and_downloads_rewrite
    CyberforumsFeicode::ApiClient.http_adapter = lambda do |_method, uri, _headers, _body, _timeout|
      case uri.path
      when "/api/v1/repos/WenPai-org/wpsss/pulls/12"
        [200, JSON.generate(
          "title" => "修复回调签名校验 <img src=x onerror=alert(1)>",
          "body" => "修复了 **HMAC** 校验细节 ✨",
          "state" => "closed",
          "merged" => true,
          "html_url" => "javascript:alert(1)",
          "user" => { "login" => "dev<1>" },
          "labels" => [{ "name" => "security" }],
        )]
      when "/api/v1/repos/WenPai-org/wpsss/releases/tags/v1.5.0"
        [200, JSON.generate(
          "tag_name" => "v1.5.0",
          "name" => "WPSSS v1.5.0 正式版 🎉",
          "body" => "新增阿里云 OSS 分片上传支持。",
          "draft" => false,
          "prerelease" => false,
          "published_at" => "2026-11-26T10:00:00Z",
          "html_url" => "https://feicode.com/WenPai-org/wpsss/releases/tag/v1.5.0",
          "assets" => [
            {
              "name" => "wpsss-1.5.0.zip",
              "browser_download_url" => "https://feicode.com/WenPai-org/wpsss/releases/download/v1.5.0/wpsss-1.5.0.zip",
            },
            {
              "name" => "wpsss-1.5.0.zip.sha256",
              "browser_download_url" => "https://feicode.com/WenPai-org/wpsss/releases/download/v1.5.0/wpsss-1.5.0.zip.sha256",
            },
          ],
        )]
      when "/api/v1/repos/WenPai-org/wpsss/contents/src/app.rb"
        code = "line1\ndef greet(x)\n  puts \"<b>\#{x}</b>\"\nend\nline5\n"
        [200, JSON.generate(
          "type" => "file",
          "encoding" => "base64",
          "size" => code.bytesize,
          "content" => Base64.encode64(code),
        )]
      else
        [404, ""]
      end
    end

    # PR card: merged badge, XSS escaped, javascript: URL neutralized to fallback
    pr_html = Onebox::Engine::FeicodeOnebox.new("https://feicode.com/WenPai-org/wpsss/pulls/12").to_html
    assert_includes pr_html, "cf-fc-badge--merged"
    assert_includes pr_html, "已合并"
    assert_includes pr_html, "&lt;img src=x onerror=alert(1)&gt;"
    refute_includes pr_html, "javascript:alert(1)"
    assert_includes pr_html, "https://feicode.com/WenPai-org/wpsss/pulls/12"
    refute_includes pr_html, "✨"

    # Release card: downloads.feicode.com rewrite & .sha256 skipped
    rel_html = Onebox::Engine::FeicodeOnebox.new("https://feicode.com/WenPai-org/wpsss/releases/tag/v1.5.0").to_html
    assert_includes rel_html, "https://downloads.feicode.com/WenPai-org/wpsss/releases/download/v1.5.0/wpsss-1.5.0.zip"
    refute_includes rel_html, ".sha256"
    refute_includes rel_html, "🎉"

    # Blob card: line range #L2-L4 & XSS escaping in code
    blob_html = Onebox::Engine::FeicodeOnebox.new("https://feicode.com/WenPai-org/wpsss/src/branch/main/src/app.rb#L2-L4").to_html
    assert_includes blob_html, "main L2-L4"
    assert_includes blob_html, %(<span class="cf-fc-ln">2</span>)
    assert_includes blob_html, %(<span class="cf-fc-ln">4</span>)
    refute_includes blob_html, %(<span class="cf-fc-ln">1</span>)
    refute_includes blob_html, %(<span class="cf-fc-ln">5</span>)
    assert_includes blob_html, "&lt;b&gt;"
    refute_includes blob_html, "<b>"
  end

  # =========================================================================
  # 2. Webhook HMAC-SHA256 verification & Controller auth
  # =========================================================================

  def test_webhook_hmac_verification_positive_and_negative
    verifier = CyberforumsFeicode::WebhookVerifier
    body = '{"action":"published"}'
    secret = "super-secret-key"
    sig = verifier.compute_signature(body, secret)

    assert verifier.valid?(raw_body: body, signature: sig, secret: secret)
    assert verifier.valid?(raw_body: body, signature: "sha256=#{sig}", secret: secret)
    assert verifier.valid?(raw_body: body, signature: "SHA256=#{sig.upcase}", secret: secret)

    refute verifier.valid?(raw_body: body, signature: sig, secret: "")
    refute verifier.valid?(raw_body: body, signature: "", secret: secret)
    refute verifier.valid?(raw_body: "#{body} ", signature: sig, secret: secret)
    refute verifier.valid?(raw_body: body, signature: "0" * 64, secret: secret)
    refute verifier.valid?(raw_body: body, signature: "not-hex", secret: secret)
  end

  def test_webhooks_controller_enforces_secret_signature_and_dispatch
    controller = CyberforumsFeicode::WebhooksController.new
    body = JSON.generate("zen" => "ping")
    sig = CyberforumsFeicode::WebhookVerifier.compute_signature(body, SiteSetting.cyberforums_feicode_webhook_secret)

    # 1. Missing configured secret -> 401
    SiteSetting.cyberforums_feicode_webhook_secret = ""
    controller.request = FakeRequest.new(body, { "X-Forgejo-Signature" => sig, "X-Forgejo-Event" => "ping" })
    controller.receive
    assert_equal :unauthorized, controller.rendered[:status]

    # 2. Bad signature -> 403
    SiteSetting.cyberforums_feicode_webhook_secret = "test-webhook-secret-2026"
    controller.request = FakeRequest.new(body, { "X-Forgejo-Signature" => "f" * 64, "X-Forgejo-Event" => "ping" })
    controller.receive
    assert_equal :forbidden, controller.rendered[:status]

    # 3. Valid X-Hub-Signature-256 ping -> 200
    controller.request = FakeRequest.new(body, { "X-Hub-Signature-256" => "sha256=#{sig}", "X-Forgejo-Event" => "ping" })
    controller.receive
    assert_equal :ok, controller.rendered[:status]
    assert_equal true, controller.rendered[:json][:ok]
    assert_equal "pong", controller.rendered[:json][:status]
  end

  # =========================================================================
  # 3. Layer 2: Release Webhook (downloads rewrite, idempotency, private guard)
  # =========================================================================

  def test_release_webhook_creates_topic_rewrites_downloads_and_dedupes
    payload = {
      "action" => "published",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "release" => {
        "tag_name" => "v2.0.0",
        "name" => "文派智储 v2.0.0 🚀",
        "body" => "- 新增对象存储多桶路由 🎉\n- 修复回调超时问题",
        "draft" => false,
        "prerelease" => false,
        "published_at" => "2026-11-26T12:00:00Z",
        "html_url" => "https://feicode.com/WenPai-org/wpsss/releases/tag/v2.0.0",
        "assets" => [
          {
            "name" => "wpsss-2.0.0.zip",
            "browser_download_url" => "https://feicode.com/WenPai-org/wpsss/releases/download/v2.0.0/wpsss-2.0.0.zip",
          },
        ],
      },
    }

    res1 = CyberforumsFeicode::ReleaseHandler.handle(payload)
    assert_equal "created", res1[:status]
    assert_equal 2, res1[:category_id]
    assert_equal "WenPai-org/wpsss:v2.0.0", res1[:release_key]
    assert_equal 1, PostCreator.created.length

    created = PostCreator.created.first[:opts]
    assert_equal ["changelog"], created[:tags]
    assert_equal 2, created[:category]
    assert_includes created[:raw], "https://downloads.feicode.com/WenPai-org/wpsss/releases/download/v2.0.0/wpsss-2.0.0.zip"
    refute_includes created[:title], "🚀"
    refute_includes created[:raw], "🎉"

    # Second identical delivery is strictly skipped via TopicCustomField
    res2 = CyberforumsFeicode::ReleaseHandler.handle(payload)
    assert_equal "skipped", res2[:status]
    assert_equal "duplicate", res2[:reason]
    assert_equal 1, PostCreator.created.length
  end

  def test_release_webhook_skips_draft_prerelease_and_blocks_private_categories
    base = {
      "action" => "published",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "release" => {
        "tag_name" => "v2.1.0-beta.1",
        "draft" => false,
        "prerelease" => true,
      },
    }
    assert_equal "draft_or_prerelease", CyberforumsFeicode::ReleaseHandler.handle(base)[:reason]

    draft = base.merge("release" => { "tag_name" => "v2.1.0", "draft" => true, "prerelease" => false })
    assert_equal "draft_or_prerelease", CyberforumsFeicode::ReleaseHandler.handle(draft)[:reason]

    # Private categories 3, 23, 56 and read_restricted 99 MUST be blocked even if present in repo_map_json!
    %w[Internal/manager-repo Internal/vm-repo Internal/shenshou-repo Internal/restricted-repo].each do |repo_name|
      priv_payload = {
        "action" => "published",
        "repository" => { "full_name" => repo_name },
        "release" => { "tag_name" => "v1.0.0", "draft" => false, "prerelease" => false },
      }
      res = CyberforumsFeicode::ReleaseHandler.handle(priv_payload)
      assert_equal "ignored", res[:status], "Expected private repo #{repo_name} to be blocked"
      assert_equal "unmapped_or_private_category", res[:reason]
    end

    assert_empty PostCreator.created
  end

  # =========================================================================
  # 4. Layer 3: PR merged & Issue closed resolution + Boards sync + Private guard
  # =========================================================================

  def test_pr_merged_extracts_refs_updates_status_syncs_boards_and_dedupes
    t1 = FakeTopic.new(id: 101, category_id: 2, tags: %w[bug status-in-progress wpsss])
    t2 = FakeTopic.new(id: 102, category_id: 6, tags: %w[status-triage])
    t_priv3 = FakeTopic.new(id: 103, category_id: 3, tags: %w[status-planned])
    t_priv23 = FakeTopic.new(id: 104, category_id: 23, tags: %w[status-planned])
    t_priv56 = FakeTopic.new(id: 105, category_id: 56, tags: %w[status-planned])
    t_pm = FakeTopic.new(id: 106, category_id: nil, archetype: "private_message", tags: %w[status-triage])

    [t1, t2, t_priv3, t_priv23, t_priv56, t_pm].each { |t| Topic.register(t) }

    pr_payload = {
      "action" => "closed",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "pull_request" => {
        "number" => 88,
        "merged" => true,
        "title" => "fix: 解决上传中断问题 (cyberforums#101) 🚀",
        "body" => <<~MD,
          关联反馈：
          - https://meta.cyberforums.com/t/upload-timeout/102
          - `cyberforums#103`
          - https://meta.cyberforums.com/t/-/104
          - cyberforums#105
          - cyberforums#106
        MD
        "html_url" => "https://feicode.com/WenPai-org/wpsss/pulls/88",
      },
    }

    res = CyberforumsFeicode::ResolutionHandler.handle("pull_request", pr_payload)
    assert_equal "processed", res[:status]
    assert_equal [101, 102], res[:resolved].map { |r| r[:topic_id] }.sort
    assert_equal [103, 104, 105, 106], res[:skipped].map { |s| s[:topic_id] }.sort

    # Verify status tags transitioned cleanly while preserving non-status tags
    assert_equal %w[bug wpsss status-resolved], t1.tags.map(&:name)
    assert_equal %w[status-resolved], t2.tags.map(&:name)
    # Private topics untouched
    assert_equal %w[status-planned], t_priv3.tags.map(&:name)
    assert_equal %w[status-planned], t_priv23.tags.map(&:name)
    assert_equal %w[status-planned], t_priv56.tags.map(&:name)

    # Boards sync triggered only for public topics
    assert_equal [101, 102], Boards::TopicSync.synced_topic_ids.sort
    # Concise zero-Emoji replies created
    assert_equal 2, PostCreator.created.length
    PostCreator.created.each do |entry|
      refute_includes entry[:opts][:raw], "🚀"
      assert_includes entry[:opts][:raw], "status-resolved"
      assert_includes entry[:opts][:raw], "https://feicode.com/WenPai-org/wpsss/pulls/88"
    end
    refute t1.closed?

    # Duplicate webhook delivery is strictly idempotent
    res_dup = CyberforumsFeicode::ResolutionHandler.handle("pull_request", pr_payload)
    assert_empty res_dup[:resolved]
    assert_equal 2, PostCreator.created.length
  end

  def test_unmerged_pr_ignored_and_issue_closed_supports_auto_close
    t = FakeTopic.new(id: 201, category_id: 2, tags: %w[status-waiting-user])
    Topic.register(t)

    unmerged = {
      "action" => "closed",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "pull_request" => {
        "number" => 90,
        "merged" => false,
        "title" => "WIP cyberforums#201",
        "body" => "",
      },
    }
    assert_equal "ignored", CyberforumsFeicode::ResolutionHandler.handle("pull_request", unmerged)[:status]
    assert_empty PostCreator.created

    SiteSetting.cyberforums_feicode_auto_close_on_resolve = true
    issue_closed = {
      "action" => "closed",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "issue" => {
        "number" => 15,
        "title" => "修复完成",
        "body" => "来源：https://meta.cyberforums.com/t/-/201",
        "html_url" => "https://feicode.com/WenPai-org/wpsss/issues/15",
      },
    }
    res = CyberforumsFeicode::ResolutionHandler.handle("issues", issue_closed)
    assert_equal 1, res[:resolved].length
    assert_equal %w[status-resolved], t.tags.map(&:name)
    assert t.closed?, "Expected topic to auto-close when auto_close_on_resolve is true"
  end

  # =========================================================================
  # 5. Layer 2B: Forum -> FeiCode Issue Creator (idempotency & private guard)
  # =========================================================================

  def test_issue_creator_creates_feicode_issue_with_backlink_and_dedupes
    topic = FakeTopic.new(
      id: 301,
      title: "建议支持自定义 OSS 端点 ✨",
      category_id: 2,
      tags: %w[feature sync-to-feicode],
    )
    Topic.register(topic)

    api_requests = []
    CyberforumsFeicode::ApiClient.http_adapter = lambda do |method, uri, headers, body, _timeout|
      api_requests << { method: method, uri: uri.to_s, auth: headers["Authorization"], body: JSON.parse(body) }
      [201, JSON.generate(
        "number" => 77,
        "title" => JSON.parse(body)["title"],
        "html_url" => "https://feicode.com/WenPai-org/wp-china-yes/issues/77",
      )]
    end

    res1 = CyberforumsFeicode::IssueCreator.on_topic_tags_changed(
      topic,
      { old_tag_names: %w[feature], new_tag_names: %w[feature sync-to-feicode] },
    )

    assert_equal "created", res1[:status]
    assert_equal "WenPai-org/wp-china-yes", res1[:repo]
    assert_equal 77, res1[:issue_number]
    assert_equal "https://feicode.com/WenPai-org/wp-china-yes/issues/77", res1[:issue_url]

    assert_equal 1, api_requests.length
    req = api_requests.first
    assert_equal :post, req[:method]
    assert_equal "https://feicode.com/api/v1/repos/WenPai-org/wp-china-yes/issues", req[:uri]
    assert_equal "token test-api-token-secret", req[:auth]
    assert_includes req[:body]["body"], "https://meta.cyberforums.com/t/-/301"
    assert_includes req[:body]["body"], "cyberforums#301"
    refute_includes req[:body]["title"], "✨"

    # Reply posted on topic with FeiCode Issue URL
    assert_equal 1, PostCreator.created.length
    assert_includes PostCreator.created.first[:opts][:raw], "https://feicode.com/WenPai-org/wp-china-yes/issues/77"

    # Second tag event is strictly idempotent via TopicCustomField feicode_issue_url
    res2 = CyberforumsFeicode::IssueCreator.on_topic_tags_changed(
      topic,
      { old_tag_names: %w[feature sync-to-feicode], new_tag_names: %w[feature sync-to-feicode status-planned] },
    )
    assert_equal "skipped", res2[:status]
    assert_equal "already_synced", res2[:reason]
    assert_equal 1, api_requests.length
  end

  def test_issue_creator_strictly_blocks_private_categories_and_missing_token
    api_calls = 0
    CyberforumsFeicode::ApiClient.http_adapter = lambda do |*_args|
      api_calls += 1
      [201, '{"number":1,"html_url":"https://feicode.com/x/y/issues/1"}']
    end

    # Private categories 3, 23, 56, read_restricted 99, and PMs MUST NEVER sync to FeiCode
    [3, 23, 56, 99].each_with_index do |cid, idx|
      t = FakeTopic.new(id: 400 + idx, category_id: cid, tags: %w[sync-to-feicode])
      Topic.register(t)
      res = CyberforumsFeicode::IssueCreator.on_topic_tags_changed(t, { new_tag_names: %w[sync-to-feicode] })
      assert_equal "skipped", res[:status]
      assert_equal "private_or_restricted", res[:reason]
    end

    pm = FakeTopic.new(id: 410, category_id: nil, archetype: "private_message", tags: %w[sync-to-feicode])
    Topic.register(pm)
    assert_equal "private_or_restricted",
                 CyberforumsFeicode::IssueCreator.on_topic_tags_changed(pm, { new_tag_names: %w[sync-to-feicode] })[:reason]

    # Missing API token skips safely
    SiteSetting.cyberforums_feicode_api_token = ""
    pub = FakeTopic.new(id: 411, category_id: 2, tags: %w[sync-to-feicode])
    Topic.register(pub)
    assert_equal "missing_token",
                 CyberforumsFeicode::IssueCreator.on_topic_tags_changed(pub, { new_tag_names: %w[sync-to-feicode] })[:reason]

    assert_equal 0, api_calls
  end

  # =========================================================================
  # 6. v0.2.0: ApiClient.fetch_latest_release & CategoryReleasesController
  # =========================================================================

  def test_fetch_latest_release_skips_draft_prerelease_and_rewrites_downloads
    seen_auth = []
    CyberforumsFeicode::ApiClient.http_adapter = lambda do |_method, uri, headers, _body, _timeout|
      seen_auth << headers["Authorization"]
      assert_equal "/api/v1/repos/WenPai-org/motucloud/releases?limit=10", uri.request_uri
      [200, JSON.generate([
        { "tag_name" => "v3.0.0", "name" => "Draft", "draft" => true, "prerelease" => false },
        { "tag_name" => "v2.9.0-rc.1", "name" => "RC1", "draft" => false, "prerelease" => true },
        {
          "tag_name" => "v2.8.0",
          "name" => "MotuCloud v2.8.0 🚀",
          "draft" => false,
          "prerelease" => false,
          "published_at" => "2026-11-26T08:30:00Z",
          "html_url" => "https://feicode.com/WenPai-org/motucloud/releases/tag/v2.8.0",
          "assets" => [
            {
              "name" => "motucloud-2.8.0.zip.sha256",
              "size" => 96,
              "browser_download_url" => "https://feicode.com/WenPai-org/motucloud/releases/download/v2.8.0/motucloud-2.8.0.zip.sha256",
            },
            {
              "name" => "motucloud-2.8.0.zip",
              "size" => 2_457_600,
              "browser_download_url" => "https://feicode.com/WenPai-org/motucloud/releases/download/v2.8.0/motucloud-2.8.0.zip",
            },
          ],
        },
      ])]
    end

    rel = CyberforumsFeicode::ApiClient.fetch_latest_release("WenPai-org", "motucloud")
    refute_nil rel
    assert_equal "v2.8.0", rel[:tag_name]
    assert_equal "MotuCloud v2.8.0", rel[:name]
    assert_equal "2026-11-26T08:30:00Z", rel[:published_at]
    assert_equal "https://feicode.com/WenPai-org/motucloud/releases/tag/v2.8.0", rel[:html_url]
    assert_equal "https://downloads.feicode.com/WenPai-org/motucloud/releases/download/v2.8.0/motucloud-2.8.0.zip", rel[:download_url]
    assert_equal "motucloud-2.8.0.zip", rel[:asset_name]
    assert_equal 2_457_600, rel[:asset_size]
    assert_equal [nil], seen_auth

    assert_nil CyberforumsFeicode::ApiClient.fetch_latest_release("../bad", "repo")
  end

  def test_category_releases_controller_caches_attaches_changelog_and_blocks_private
    Topic.register(FakeTopic.new(id: 601, slug: "motucloud-v2-8-0", category_id: 6, tags: %w[changelog]))
    calls = 0
    CyberforumsFeicode::ApiClient.http_adapter = lambda do |_method, _uri, _headers, _body, _timeout|
      calls += 1
      [200, JSON.generate([
        {
          "tag_name" => "v2.8.0",
          "name" => "v2.8.0",
          "draft" => false,
          "prerelease" => false,
          "published_at" => "2026-11-26T08:30:00Z",
          "html_url" => "https://feicode.com/WenPai-org/motucloud/releases/tag/v2.8.0",
          "assets" => [
            {
              "name" => "motucloud-2.8.0.zip",
              "size" => 1024,
              "browser_download_url" => "https://feicode.com/WenPai-org/motucloud/releases/download/v2.8.0/motucloud-2.8.0.zip",
            },
          ],
        },
      ])]
    end

    ctrl = CyberforumsFeicode::CategoryReleasesController.new
    ctrl.params = { category_id: "6" }
    ctrl.show
    assert_equal :ok, ctrl.rendered[:status]
    rel = ctrl.rendered[:json][:release]
    refute_nil rel
    assert_equal "WenPai-org/motucloud", rel[:repo]
    assert_equal "v2.8.0", rel[:tag_name]
    assert_equal "/t/motucloud-v2-8-0/601", rel[:changelog_topic_url]
    assert_includes rel[:download_url], "https://downloads.feicode.com/"
    assert_equal 600, Discourse.cache.last_expires_in
    assert_equal 1, calls

    # Second hit uses Discourse.cache without HTTP call
    ctrl.show
    assert_equal 1, calls

    # Private / read_restricted categories and guardian denial return { release: nil } with zero HTTP calls
    [3, 23, 56, 99, 999].each do |cid|
      ctrl.params = { category_id: cid.to_s }
      ctrl.show
      assert_nil ctrl.rendered[:json][:release], "Expected nil release for category #{cid}"
    end
    ctrl.guardian.can_see_override = false
    ctrl.params = { category_id: "6" }
    ctrl.show
    assert_nil ctrl.rendered[:json][:release]
    ctrl.guardian.can_see_override = nil

    # Disabled category bar returns { release: nil }
    SiteSetting.cyberforums_feicode_category_bar_enabled = false
    ctrl.show
    assert_nil ctrl.rendered[:json][:release]

    # Network error degrades gracefully without raising 500
    SiteSetting.cyberforums_feicode_category_bar_enabled = true
    Discourse.cache.clear
    CyberforumsFeicode::ApiClient.http_adapter = lambda { |*_args| raise Timeout::Error, "timed out" }
    ctrl.show
    assert_equal :ok, ctrl.rendered[:status]
    assert_nil ctrl.rendered[:json][:release]
  end

  # =========================================================================
  # 7. v0.2.0: WebhookLog ring buffer, WebhooksController logging, AdminController
  # =========================================================================

  def test_webhook_log_ring_buffer_truncates_at_50_and_scrubs_sensitive_data
    65.times do |i|
      CyberforumsFeicode::WebhookLog.record(
        event: "ping",
        delivery_id: "delivery-#{i + 1}",
        repo: "WenPai-org/wpsss",
        action: "ping",
        status: "pong",
        http_status: 200,
        duration_ms: i,
        summary: "ok #{i + 1} secret=test-webhook-secret-2026 token=test-api-token-secret alice@example.com 🚀",
      )
    end

    logs = CyberforumsFeicode::WebhookLog.recent
    assert_equal 50, logs.length
    assert_equal "delivery-65", logs.first["delivery_id"]
    assert_equal "delivery-16", logs.last["delivery_id"]

    serialized = JSON.generate(logs)
    refute_includes serialized, "test-webhook-secret-2026"
    refute_includes serialized, "test-api-token-secret"
    refute_includes serialized, "alice@example.com"
    refute_includes serialized, "🚀"
  end

  def test_webhooks_controller_logs_all_branches_and_routes_label_sync
    topic = FakeTopic.new(id: 701, category_id: 2, tags: %w[bug status-triage])
    Topic.register(topic)
    ctrl = CyberforumsFeicode::WebhooksController.new

    # 403 invalid signature is logged without leaking secret
    ctrl.request = FakeRequest.new('{"zen":"hi"}', { "X-Forgejo-Signature" => "a" * 64, "X-Forgejo-Event" => "ping", "X-Forgejo-Delivery" => "d-403" })
    ctrl.receive
    assert_equal :forbidden, ctrl.rendered[:status]

    # 200 issues labeled dispatches to LabelSyncHandler and logs
    labeled_body = JSON.generate(
      "action" => "labeled",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "label" => { "name" => "in-progress" },
      "issue" => { "number" => 22, "state" => "open", "title" => "cyberforums#701", "body" => "", "labels" => [{ "name" => "in-progress" }] },
    )
    sig = CyberforumsFeicode::WebhookVerifier.compute_signature(labeled_body, SiteSetting.cyberforums_feicode_webhook_secret)
    ctrl.request = FakeRequest.new(labeled_body, { "X-Forgejo-Signature" => sig, "X-Forgejo-Event" => "issues", "X-Forgejo-Delivery" => "d-200" })
    ctrl.receive
    assert_equal :ok, ctrl.rendered[:status]
    assert_equal %w[bug status-in-progress], topic.tags.map(&:name)

    logs = CyberforumsFeicode::WebhookLog.recent
    assert_equal 2, logs.length
    assert_equal "d-200", logs[0]["delivery_id"]
    assert_equal 200, logs[0]["http_status"]
    assert_equal "WenPai-org/wpsss", logs[0]["repo"]
    assert_equal "labeled", logs[0]["action"]
    assert_equal "d-403", logs[1]["delivery_id"]
    assert_equal 403, logs[1]["http_status"]
  end

  def test_admin_controller_status_and_test_repo_whitelist_ssrf_guard
    CyberforumsFeicode::WebhookLog.record(event: "ping", status: "pong", http_status: 200, duration_ms: 3, summary: "pong")

    ctrl = CyberforumsFeicode::AdminController.new
    ctrl.status
    assert_equal :ok, ctrl.rendered[:status]
    body = ctrl.rendered[:json]
    assert_equal "0.2.0", body[:version]
    assert_equal true, body[:webhook_secret_configured]
    assert_equal true, body[:api_token_configured]
    assert_equal 3, body[:repo_count]
    assert_equal 1, body[:recent_logs].length
    serialized = JSON.generate(body)
    refute_includes serialized, "test-webhook-secret-2026"
    refute_includes serialized, "test-api-token-secret"

    # Non-whitelisted or private-mapped repo is strictly rejected (SSRF guard)
    http_calls = 0
    CyberforumsFeicode::ApiClient.http_adapter = lambda do |_method, uri, headers, _body, _timeout|
      http_calls += 1
      assert_nil headers["Authorization"]
      if uri.path.end_with?("/releases")
        [200, JSON.generate([{ "tag_name" => "v2.4.0", "draft" => false, "prerelease" => false }])]
      else
        [200, JSON.generate("full_name" => "WenPai-org/wpsss", "stars_count" => 55, "private" => false)]
      end
    end

    %w[Evil/ssrf-target Internal/manager-repo ../etc/passwd].each do |bad_repo|
      ctrl.params = { repo: bad_repo }
      ctrl.test_repo
      assert_equal :unprocessable_entity, ctrl.rendered[:status]
      assert_equal "repo_not_whitelisted", ctrl.rendered[:json][:error]
    end
    assert_equal 0, http_calls

    # Whitelisted public repo succeeds
    ctrl.params = { repo: "WenPai-org/wpsss" }
    ctrl.test_repo
    assert_equal :ok, ctrl.rendered[:status]
    assert_equal true, ctrl.rendered[:json][:ok]
    assert_equal "v2.4.0", ctrl.rendered[:json][:latest_tag]
    assert_equal 55, ctrl.rendered[:json][:stars]
    assert_equal 2, http_calls
  end

  # =========================================================================
  # 8. v0.2.0: LabelSyncHandler & Multi-topic ResolutionHandler idempotency
  # =========================================================================

  def test_label_sync_handler_maps_status_protects_private_and_resolved_and_reopens
    pub = FakeTopic.new(id: 801, category_id: 2, tags: %w[bug status-triage])
    resolved = FakeTopic.new(id: 802, category_id: 2, tags: %w[bug status-resolved])
    priv = FakeTopic.new(id: 803, category_id: 3, tags: %w[status-triage])
    [pub, resolved, priv].each { |t| Topic.register(t) }

    labeled = {
      "action" => "labeled",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "label" => { "name" => "planned" },
      "issue" => {
        "number" => 31,
        "state" => "open",
        "title" => "排期 cyberforums#801",
        "body" => "https://meta.cyberforums.com/t/-/802 cyberforums#803",
        "labels" => [{ "name" => "planned" }],
      },
    }

    res1 = CyberforumsFeicode::LabelSyncHandler.handle(labeled)
    assert_equal "processed", res1[:status]
    assert_equal [801], res1[:updated].map { |u| u[:topic_id] }
    assert_equal %w[bug status-planned], pub.tags.map(&:name)
    assert_equal %w[bug status-resolved], resolved.tags.map(&:name)
    assert_equal %w[status-triage], priv.tags.map(&:name)
    assert_equal [801], Boards::TopicSync.synced_topic_ids

    # Idempotent repeat skips without extra Boards sync
    res_dup = CyberforumsFeicode::LabelSyncHandler.handle(labeled)
    assert_equal "skipped", res_dup[:status]
    assert_equal 1, Boards::TopicSync.synced_topic_ids.length

    # Unlabeled falls back to remaining mapped label, then clears when none left
    unlabeled_fallback = {
      "action" => "unlabeled",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "label" => { "name" => "planned" },
      "issue" => { "number" => 31, "state" => "open", "title" => "cyberforums#801", "body" => "", "labels" => [{ "name" => "waiting-user" }] },
    }
    CyberforumsFeicode::LabelSyncHandler.handle(unlabeled_fallback)
    assert_equal %w[bug status-waiting-user], pub.tags.map(&:name)

    # Explicit reopen transitions already-resolved public topic back, still blocks private
    reopened = {
      "action" => "reopened",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "issue" => { "number" => 31, "state" => "open", "title" => "cyberforums#802 cyberforums#803", "body" => "", "labels" => [{ "name" => "in-progress" }] },
    }
    res_reopen = CyberforumsFeicode::LabelSyncHandler.handle(reopened)
    assert_equal [802], res_reopen[:updated].map { |u| u[:topic_id] }
    assert_equal %w[bug status-in-progress], resolved.tags.map(&:name)
    assert_equal %w[status-triage], priv.tags.map(&:name)
  end

  def test_resolution_handler_extracts_multi_topic_refs_and_enforces_per_topic_idempotency
    t1 = FakeTopic.new(id: 901, category_id: 2, tags: %w[status-in-progress])
    t2 = FakeTopic.new(id: 902, category_id: 6, tags: %w[status-planned])
    t3 = FakeTopic.new(id: 903, category_id: 2, tags: %w[status-triage])
    t4 = FakeTopic.new(id: 904, category_id: 6, tags: %w[status-waiting-user])
    t_priv = FakeTopic.new(id: 905, category_id: 23, tags: %w[status-planned])
    [t1, t2, t3, t4, t_priv].each { |t| Topic.register(t) }

    # Pre-mark t1 as already resolved by pr:WenPai-org/wpsss#95 to verify per-topic idempotency
    TopicCustomField.create!(topic_id: 901, name: "feicode_resolved_refs", value: JSON.generate(["pr:WenPai-org/wpsss#95"]))

    pr_payload = {
      "action" => "closed",
      "repository" => { "full_name" => "WenPai-org/wpsss" },
      "pull_request" => {
        "number" => 95,
        "merged" => true,
        "title" => "fix: 批量修复（https://meta.cyberforums.com/t/901/4）",
        "body" => "关联 https://meta.cyberforums.com/t/slug-demo/902/2 与 cyberforums#902",
        "description" => "补充修复（https://meta.cyberforums.com/t/-/903）与 cyberforums#905",
        "html_url" => "https://feicode.com/WenPai-org/wpsss/pulls/95",
      },
      "commits" => [
        { "message" => "chore: close cyberforums#904 and cyberforums#901" },
      ],
    }

    res = CyberforumsFeicode::ResolutionHandler.handle("pull_request", pr_payload)
    assert_equal "processed", res[:status]
    assert_equal [902, 903, 904], res[:resolved].map { |r| r[:topic_id] }.sort
    skipped_reasons = res[:skipped].each_with_object({}) { |s, h| h[s[:topic_id]] = s[:reason] }
    assert_equal "duplicate", skipped_reasons[901]
    assert_equal "private_or_restricted", skipped_reasons[905]
    assert_equal 3, PostCreator.created.length

    # Second full delivery creates zero duplicate replies
    res2 = CyberforumsFeicode::ResolutionHandler.handle("pull_request", pr_payload)
    assert_empty res2[:resolved]
    assert_equal 3, PostCreator.created.length
  end
end
