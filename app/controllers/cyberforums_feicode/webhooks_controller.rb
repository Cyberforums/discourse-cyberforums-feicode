# frozen_string_literal: true

require "json"

module ::CyberforumsFeicode
  # Receives HMAC-SHA256 signed webhooks from Forgejo/FeiCode at
  # POST /cyberforums-feicode/webhook.
  class WebhooksController < ::ApplicationController
    requires_plugin PLUGIN_NAME

    skip_before_action :verify_authenticity_token,
                       :check_xhr,
                       :redirect_to_login_if_required,
                       :preload_json,
                       raise: false

    def receive
      raise ::Discourse::NotFound unless Config.enabled?

      secret = Config.webhook_secret
      if secret.empty?
        return render json: { error: "webhook_secret_not_configured" }, status: :unauthorized
      end

      raw_body = request.raw_post.to_s
      signature = WebhookVerifier.extract_signature(request.headers)
      unless WebhookVerifier.valid?(raw_body: raw_body, signature: signature, secret: secret)
        return render json: { error: "invalid_signature" }, status: :forbidden
      end

      payload =
        begin
          JSON.parse(raw_body)
        rescue JSON::ParserError
          return render json: { error: "invalid_json" }, status: :unprocessable_entity
        end

      event = extract_event_name(request.headers)
      result = dispatch_event(event, payload)
      render json: { ok: true, event: event }.merge(result)
    end

    private

    def extract_event_name(headers)
      (
        headers["X-Forgejo-Event"] ||
        headers["X-Gitea-Event"] ||
        headers["X-GitHub-Event"] ||
        ""
      ).to_s.strip.downcase
    end

    def dispatch_event(event, payload)
      case event
      when "ping"
        { status: "pong" }
      when "release"
        ReleaseHandler.handle(payload)
      when "issues", "pull_request"
        ResolutionHandler.handle(event, payload)
      else
        { status: "ignored", reason: "unsupported_event" }
      end
    end
  end
end
