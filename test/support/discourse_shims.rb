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

require_relative "../../lib/cyberforums_feicode/config"
require_relative "../../lib/cyberforums_feicode/url_parser"
require_relative "../../lib/cyberforums_feicode/api_client"
require_relative "../../lib/cyberforums_feicode/onebox_engine"
require_relative "../../lib/cyberforums_feicode/webhook_verifier"
require_relative "../../lib/cyberforums_feicode/webhook_log"
require_relative "../../lib/cyberforums_feicode/release_handler"
require_relative "../../lib/cyberforums_feicode/resolution_handler"
require_relative "../../lib/cyberforums_feicode/label_sync_handler"
require_relative "../../lib/cyberforums_feicode/issue_creator"
require_relative "../../app/controllers/cyberforums_feicode/webhooks_controller"
require_relative "../../app/controllers/cyberforums_feicode/category_releases_controller"
require_relative "../../app/controllers/cyberforums_feicode/admin_controller"
