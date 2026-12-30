# frozen_string_literal: true

module Results
  module PageFetching
    class ChallengeDetector
      CAPTCHA_INDICATORS = [
        "cf-chl-",
        "cf-challenge",
        "cf-browser-verification",
        "__cf_chl_tk",
        "cf_chl_opt"
      ].freeze
      CAPTCHA_REGEX = Regexp.new(
        CAPTCHA_INDICATORS.map { |indicator| Regexp.escape(indicator) }.join("|"),
        Regexp::IGNORECASE
      ).freeze
      CHALLENGE_HTTP_STATUSES = [403, 429, 502, 503, 520, 521, 522, 523, 524, 525, 526, 530].freeze

      def self.reason(response, body)
        new(response, body).reason
      end

      def initialize(response, body)
        @response = response
        @body = body.to_s
      end

      def reason
        # Cloudflare documents this header as an authoritative challenge signal,
        # independent of the HTTP status code.
        return :cf_mitigated_header if challenge_header?
        return unless CHALLENGE_HTTP_STATUSES.include?(status_code)
        return unless cloudflare_response?
        return unless @body.match?(CAPTCHA_REGEX)

        :cloudflare_body_marker
      end

      private

      def status_code = @response&.code.to_i

      def challenge_header?
        response_header("cf-mitigated").to_s.strip.casecmp("challenge").zero?
      end

      def cloudflare_response?
        response_header("server").to_s.downcase.include?("cloudflare") || response_header("cf-ray").present?
      end

      def response_header(name)
        return unless @response

        ResponseHeader.read(@response, name)
      end
    end
  end
end
