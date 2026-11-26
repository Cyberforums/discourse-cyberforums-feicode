# frozen_string_literal: true

require "json"

module ::CyberforumsFeicode
  # Receives HMAC-SHA256 signed webhooks from Forgejo/FeiCode at
  # POST /cyberforums-feicode/webhook and records sanitized delivery logs.
  class WebhooksController < ::ApplicationController
    requires_plugin PLUGIN_NAME

    skip_before_action :verify_authenticity_token,
                       :check_xhr,
                       :redirect_to_login_if_required,
                       :preload_json,
                       raise: false

    def receive
      raise ::Discourse::NotFound unless Config.enabled?

      started_at = monotonic_ms
      event = extract_event_name(request.headers)
      delivery_id = extract_delivery_id(request.headers)
      repo = ""
      action = ""

      secret = Config.webhook_secret
      if secret.empty?
        record_delivery(
          event: event,
          delivery_id: delivery_id,
          status: "rejected",
          http_status: 401,
          started_at: started_at,
          summary: "webhook_secret_not_configured",
        )
        return render json: { error: "webhook_secret_not_configured" }, status: :unauthorized
      end

      raw_body = request.raw_post.to_s
      signature = WebhookVerifier.extract_signature(request.headers)
      unless WebhookVerifier.valid?(raw_body: raw_body, signature: signature, secret: secret)
        record_delivery(
          event: event,
          delivery_id: delivery_id,
          status: "forbidden",
          http_status: 403,
          started_at: started_at,
          summary: "invalid_signature",
        )
        return render json: { error: "invalid_signature" }, status: :forbidden
      end

      payload =
        begin
          JSON.parse(raw_body)
        rescue JSON::ParserError
          record_delivery(
            event: event,
            delivery_id: delivery_id,
            status: "invalid_json",
            http_status: 422,
            started_at: started_at,
            summary: "invalid_json",
          )
          return render json: { error: "invalid_json" }, status: :unprocessable_entity
        end

      if payload.is_a?(Hash)
        repo = payload.dig("repository", "full_name").to_s.strip
        action = payload["action"].to_s.strip
      end

      result = dispatch_event(event, payload)
      record_delivery(
        event: event,
        delivery_id: delivery_id,
        repo: repo,
        action: action,
        status: result[:status].to_s,
        http_status: 200,
        started_at: started_at,
        summary: build_log_summary(event, result),
      )
      render json: { ok: true, event: event }.merge(result)
    rescue ::Discourse::NotFound
      raise
    rescue StandardError => e
      record_delivery(
        event: event || "",
        delivery_id: delivery_id || "",
        repo: repo || "",
        action: action || "",
        status: "error",
        http_status: 500,
        started_at: started_at || monotonic_ms,
        summary: e.class.name,
      )
      render json: { error: "internal_error" }, status: :internal_server_error
    end

    private

    def extract_event_name(headers)
      return "" unless headers

      (
        headers["X-Forgejo-Event"] ||
        headers["X-Gitea-Event"] ||
        headers["X-GitHub-Event"] ||
        ""
      ).to_s.strip.downcase
    end

    def extract_delivery_id(headers)
      return "" unless headers

      (
        headers["X-Forgejo-Delivery"] ||
        headers["X-Gitea-Delivery"] ||
        headers["X-GitHub-Delivery"] ||
        ""
      ).to_s.strip
    end

    def dispatch_event(event, payload)
      case event
      when "ping"
        { status: "pong" }
      when "release"
        ReleaseHandler.handle(payload)
      when "issues"
        action = payload.is_a?(Hash) ? payload["action"].to_s.strip.downcase : ""
        if %w[labeled unlabeled reopened].include?(action)
          LabelSyncHandler.handle(payload)
        else
          ResolutionHandler.handle(event, payload)
        end
      when "pull_request"
        ResolutionHandler.handle(event, payload)
      else
        { status: "ignored", reason: "unsupported_event" }
      end
    end

    def build_log_summary(event, result)
      return event.to_s unless result.is_a?(Hash)

      status = result[:status].to_s
      return "pong" if status == "pong"

      parts = [status]
      parts << result[:reason].to_s if result[:reason]
      parts << "topic##{result[:topic_id]}" if result[:topic_id]
      parts << "release=#{result[:release_key]}" if result[:release_key]
      if result[:resolved].is_a?(Array)
        parts << "resolved=#{result[:resolved].length}"
      end
      if result[:updated].is_a?(Array)
        parts << "updated=#{result[:updated].length}"
      end
      parts << "tag=#{result[:target_tag]}" if result[:target_tag]
      parts.reject(&:empty?).join(" ")
    end

    def record_delivery(event:, status:, http_status:, started_at:, delivery_id: "", repo: "", action: "", summary: "")
      WebhookLog.record(
        event: event,
        delivery_id: delivery_id,
        repo: repo,
        action: action,
        status: status,
        http_status: http_status,
        duration_ms: [monotonic_ms - started_at, 0].max,
        summary: summary,
      )
    end

    def monotonic_ms
      (Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1000).round
    end
  end
end
