# frozen_string_literal: true

require_relative "../support/feicode_test_helper"

class FeicodeAdminAndLabelSyncTest < FeicodePluginTestCase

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
