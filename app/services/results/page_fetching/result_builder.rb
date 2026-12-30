# frozen_string_literal: true

module Results
  module PageFetching
    class ResultBuilder
      def initialize(url:, request_profile:)
        @url = url
        @request_profile = request_profile
      end

      def call(stream_result)
        response = stream_result.response
        captcha_reason = ChallengeDetector.reason(response, stream_result.body)
        return captcha_result(response, captcha_reason) if captcha_reason
        return empty_result(:error, response) if stream_result.body.nil?
        return http_error_result(response) unless successful_response?(response, stream_result.body)

        ContentExtraction::StreamingPageBodyProcessor.call(
          stream_result.body,
          url: @url,
          response: response,
          truncated: stream_result.truncated || response&.code.to_i == 206
        )
      end

      def failure(error, permanent: false)
        log_fetch_failure(error)
        empty_result(:error, nil, permanent: permanent)
      end

      def log_status(label, response, reason = nil)
        details = [
          "host=#{fetch_host}",
          "proxy=#{@request_profile.tor_proxy_host}",
          "status=#{response&.code}",
          "server=#{response_header(response, 'server')}",
          "cf_ray=#{response_header(response, 'cf-ray')}",
          "retry_after=#{response_header(response, 'retry-after')}",
          ("reason=#{reason}" if reason)
        ].compact.join(" ")
        Rails.logger.info("[StreamingPageFetcher] #{label}: #{details}")
      end

      def self.successful_response?(response, body)
        return !body.to_s.empty? if response.equal?(nil)

        response.code.to_i.between?(200, 299)
      end

      private

      def successful_response?(response, body)
        self.class.successful_response?(response, body)
      end

      def captcha_result(response, reason)
        log_status("Cloudflare challenge", response, reason)
        empty_result(:captcha, response, captcha_reason: reason)
      end

      def http_error_result(response)
        log_status("HTTP error", response)
        empty_result(:error, response)
      end

      def empty_result(status, response, permanent: false, captcha_reason: nil)
        PageFetcher::FetchResult.new(
          text: "",
          status: status,
          status_code: response&.code&.to_i,
          permanent: permanent,
          retry_after: RetryAfterParser.seconds(response_header(response, "retry-after")),
          captcha_reason: captcha_reason
        )
      end

      def log_fetch_failure(error)
        Rails.logger.warn(
          "[StreamingPageFetcher] Failed to fetch host=#{fetch_host} " \
          "proxy=#{@request_profile.tor_proxy_host}: #{error.class}: #{error.message}"
        )
      end

      def fetch_host
        Addressable::URI.parse(@url).host || "unknown"
      rescue Addressable::URI::InvalidURIError, URI::InvalidURIError
        "invalid"
      end

      def response_header(response, name)
        ResponseHeader.read(response, name)
      end
    end
  end
end
