# frozen_string_literal: true

require "uri"

module Results
  module PageFetching
    class Navigator
      def initialize(request_profile:, sleeper:, max_redirects:, max_loading_retries:)
        @request_profile = request_profile
        @sleeper = sleeper
        @max_redirects = max_redirects
        @max_loading_retries = max_loading_retries
      end

      def call(source_uri:, navigation:, context:, deadline:)
        validate_redirect_limit!(context)
        redirect_uri = destination_uri(source_uri, navigation.url)
        wait_before_navigation(navigation.delay, deadline)
        referer = ReferrerPolicy.for(source_uri, redirect_uri)
        log_navigation(source_uri, redirect_uri, navigation.source)
        context.redirected(
          url: redirect_uri.to_s,
          referer: referer,
          max_loading_retries: @max_loading_retries
        )
      end

      private

      def validate_redirect_limit!(context)
        return if context.redirects_remaining.positive?

        raise "Too many page redirects (limit #{@max_redirects})"
      end

      def destination_uri(source_uri, target)
        destination = Addressable::URI.join(source_uri.to_s, target.to_s).normalize
        redirect_uri = URI.parse(destination.to_s)
        return redirect_uri if SafeUrlValidator.safe?(redirect_uri.to_s)

        raise UnsafeUrlError, "SSRF blocked: unsafe redirect destination (#{redirect_uri})"
      end

      def wait_before_navigation(delay, deadline)
        seconds = delay.to_f
        return unless seconds.positive?

        deadline.check!
        @sleeper.sleep([seconds, deadline.remaining].min)
      end

      def log_navigation(source_uri, destination_uri, source)
        Rails.logger.info(
          "[StreamingPageFetcher] Following #{source} navigation host=#{source_uri.host} " \
          "destination=#{destination_uri.host} proxy=#{@request_profile.tor_proxy_host}"
        )
      end
    end
  end
end
