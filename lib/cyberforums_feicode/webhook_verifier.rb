# frozen_string_literal: true

require "openssl"

module ::CyberforumsFeicode
  # Constant-time HMAC-SHA256 verifier for Forgejo/Gitea/GitHub webhook signatures.
  module WebhookVerifier
    HEX_64_RE = /\A[0-9a-f]{64}\z/.freeze

    module_function

    def compute_signature(raw_body, secret)
      OpenSSL::HMAC.hexdigest("SHA256", secret.to_s, raw_body.to_s)
    end

    def extract_signature(headers)
      return "" unless headers

      raw =
        headers["X-Forgejo-Signature"] ||
        headers["X-Hub-Signature-256"] ||
        headers["X-Gitea-Signature"] ||
        ""
      raw.to_s.strip
    end

    def valid?(raw_body:, signature:, secret:)
      return false if secret.nil? || secret.empty?

      provided = normalize_signature(signature)
      return false if provided.nil?

      expected = compute_signature(raw_body, secret)
      secure_compare(expected, provided)
    end

    def normalize_signature(signature)
      s = signature.to_s.strip.downcase
      s = s.sub(/\Asha256=/, "")
      return nil unless HEX_64_RE.match?(s)

      s
    end

    def secure_compare(a, b)
      return false unless a.bytesize == b.bytesize

      if defined?(::ActiveSupport::SecurityUtils) && ::ActiveSupport::SecurityUtils.respond_to?(:secure_compare)
        return ::ActiveSupport::SecurityUtils.secure_compare(a, b)
      end

      l = a.unpack("C*")
      res = 0
      b.each_byte.with_index { |byte, i| res |= byte ^ l[i] }
      res == 0
    end
  end
end
