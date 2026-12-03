# frozen_string_literal: true

require_relative "../support/feicode_test_helper"

class FeicodeResolutionAndReleasesTest < FeicodePluginTestCase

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
end
