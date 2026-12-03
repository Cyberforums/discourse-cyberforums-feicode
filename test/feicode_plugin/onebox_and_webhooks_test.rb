# frozen_string_literal: true

require_relative "../support/feicode_test_helper"

class FeicodeOneboxAndWebhooksTest < FeicodePluginTestCase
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
end
