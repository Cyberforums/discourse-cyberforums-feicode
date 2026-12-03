# frozen_string_literal: true

require_relative "discourse_shims"

class FeicodePluginTestCase < Minitest::Test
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
end
