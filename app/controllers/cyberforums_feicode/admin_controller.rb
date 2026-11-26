# frozen_string_literal: true

module ::CyberforumsFeicode
  # Admin-only observability endpoints for `/admin/plugins/cyberforums-feicode`.
  # Exposes configuration health (booleans only for secrets), repo mappings,
  # recent 50 sanitized webhook deliveries, and a whitelist-enforced repo probe.
  class AdminController < ::ApplicationController
    requires_plugin PLUGIN_NAME
    requires_login
    before_action :ensure_admin

    def status
      map = Config.repo_map
      whitelisted = Config.whitelisted_public_repos

      render json: {
        version: CyberforumsFeicode::VERSION,
        enabled: Config.enabled?,
        onebox_enabled: Config.onebox_active?,
        category_bar_enabled: Config.category_bar_active?,
        category_bar_cache_minutes: Config.category_bar_cache_minutes,
        base_url: Config.base_url,
        downloads_base_url: Config.downloads_base_url,
        webhook_secret_configured: !Config.webhook_secret.empty?,
        api_token_configured: !Config.api_token.empty?,
        repo_count: whitelisted.length,
        repo_map: map["repos"],
        category_default_repos: map["category_default_repos"],
        whitelisted_repos: whitelisted,
        label_status_map: Config.label_status_map,
        recent_logs: WebhookLog.recent,
      }
    end

    def test_repo
      raw_repo = params[:repo].to_s.strip
      canonical = Config.canonical_whitelisted_repo(raw_repo)

      if canonical.nil?
        return render json: {
          ok: false,
          repo: raw_repo,
          latency_ms: 0,
          latest_tag: nil,
          stars: nil,
          error: "repo_not_whitelisted",
        }, status: :unprocessable_entity
      end

      owner, repo = canonical.split("/", 2)
      started_at = monotonic_ms
      info = ApiClient.fetch_repo_info(owner, repo)

      if info.nil?
        return render json: {
          ok: false,
          repo: canonical,
          latency_ms: elapsed_ms(started_at),
          latest_tag: nil,
          stars: nil,
          error: "repo_unreachable_or_private",
        }
      end

      latest = ApiClient.fetch_latest_release(owner, repo)
      render json: {
        ok: true,
        repo: info["full_name"].to_s,
        latency_ms: elapsed_ms(started_at),
        latest_tag: latest ? latest[:tag_name] : nil,
        stars: info["stars_count"].to_i,
        error: nil,
      }
    rescue StandardError => e
      render json: {
        ok: false,
        repo: canonical || raw_repo,
        latency_ms: started_at ? elapsed_ms(started_at) : 0,
        latest_tag: nil,
        stars: nil,
        error: e.class.name,
      }
    end

    private

    def monotonic_ms
      (Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1000).round
    end

    def elapsed_ms(started_at)
      [monotonic_ms - started_at, 0].max
    end
  end
end
