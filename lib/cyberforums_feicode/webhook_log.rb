# frozen_string_literal: true

require "time"

module ::CyberforumsFeicode
  # Lightweight ring buffer of the last 50 sanitized webhook deliveries stored in
  # Discourse PluginStore. Never persists secrets, tokens, raw request bodies,
  # signatures, or user emails.
  module WebhookLog
    STORE_KEY = "webhook_logs_v1"
    MAX_ENTRIES = 50
    EMAIL_RE = /[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/.freeze
    TOKEN_RE = /(?:token|bearer|secret|signature|authorization)\s*[:=]\s*\S+/i.freeze

    module_function

    def record(
      event:,
      status:,
      http_status:,
      duration_ms: 0,
      delivery_id: nil,
      repo: nil,
      action: nil,
      summary: nil
    )
      return nil unless store_available?

      entry = build_entry(
        event: event,
        delivery_id: delivery_id,
        repo: repo,
        action: action,
        status: status,
        http_status: http_status,
        duration_ms: duration_ms,
        summary: summary,
      )

      entries = read_raw_entries
      entries.unshift(entry)
      entries = entries.first(MAX_ENTRIES)
      ::PluginStore.set(PLUGIN_NAME, STORE_KEY, entries)
      entry
    rescue StandardError
      nil
    end

    def recent(limit: MAX_ENTRIES)
      return [] unless store_available?

      cap = limit.to_i
      cap = MAX_ENTRIES if cap <= 0 || cap > MAX_ENTRIES
      read_raw_entries.first(cap)
    rescue StandardError
      []
    end

    def clear!
      return unless store_available?

      if ::PluginStore.respond_to?(:remove)
        ::PluginStore.remove(PLUGIN_NAME, STORE_KEY)
      else
        ::PluginStore.set(PLUGIN_NAME, STORE_KEY, [])
      end
    rescue StandardError
      nil
    end

    def build_entry(event:, delivery_id:, repo:, action:, status:, http_status:, duration_ms:, summary:)
      {
        "ts" => Time.now.utc.iso8601,
        "event" => clean_field(event, max_len: 40),
        "delivery_id" => clean_field(delivery_id, max_len: 80),
        "repo" => clean_field(repo, max_len: 120),
        "action" => clean_field(action, max_len: 40),
        "status" => clean_field(status, max_len: 40),
        "http_status" => http_status.to_i,
        "duration_ms" => [duration_ms.to_i, 0].max,
        "summary" => clean_field(summary, max_len: 200),
      }
    end

    def clean_field(value, max_len:)
      str = Config.strip_emoji(value.to_s).gsub(/[\r\n\t]+/, " ").strip
      return "" if str.empty?

      str = scrub_secrets(str)
      str = str.gsub(EMAIL_RE, "[redacted]")
      str = str.gsub(TOKEN_RE, "[redacted]")
      str.length > max_len ? "#{str[0, max_len - 1].rstrip}…" : str
    end

    def scrub_secrets(str)
      out = str.dup
      [Config.webhook_secret, Config.api_token].each do |secret|
        s = secret.to_s.strip
        next if s.length < 4

        out.gsub!(s, "[redacted]")
      end
      out
    end

    def read_raw_entries
      raw = ::PluginStore.get(PLUGIN_NAME, STORE_KEY)
      return [] unless raw.is_a?(Array)

      raw.select { |item| item.is_a?(Hash) }.first(MAX_ENTRIES)
    end

    def store_available?
      defined?(::PluginStore) && ::PluginStore.respond_to?(:get) && ::PluginStore.respond_to?(:set)
    end
  end
end
