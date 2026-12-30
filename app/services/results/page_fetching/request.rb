# frozen_string_literal: true

require "net/http"
require "socket"

module Results
  module PageFetching
    class Request
      MAX_BYTES = 2 * 1024 * 1024
      IO_TIMEOUT = 12
      HTTP_MAX_RETRIES = 2
      CONNECT_RETRIES = 2
      CONNECT_RETRY_DELAYS = [0.5, 1.0].freeze
      CONNECT_RETRYABLE_ERRORS = [
        SocketError,
        Net::OpenTimeout,
        Errno::ECONNREFUSED,
        Errno::EHOSTUNREACH,
        Errno::ENETUNREACH
      ].freeze

      State = Struct.new(
        :body,
        :bytes_received,
        :response_from_fragment,
        :buffering_stopped,
        :truncated,
        keyword_init: true
      )
      Result = Struct.new(:body, :response, :truncated, keyword_init: true)

      def initialize(request_profile:, cookie_jar:, sleeper: Kernel)
        @request_profile = request_profile
        @cookie_jar = cookie_jar
        @sleeper = sleeper
      end

      def call(uri, referer:, no_cache:, deadline:)
        attempts = 0

        begin
          state = initial_state
          response = perform(uri, state, referer: referer, no_cache: no_cache)
          response ||= state.response_from_fragment
          @cookie_jar.absorb(response, uri)
          Result.new(body: state.body, response: response, truncated: state.truncated)
        rescue *CONNECT_RETRYABLE_ERRORS => e
          raise if attempts >= CONNECT_RETRIES || deadline.remaining.zero?

          retry_connection(uri, e, attempts, deadline)
          attempts += 1
          retry
        end
      end

      private

      def initial_state
        State.new(
          body: +"",
          bytes_received: 0,
          response_from_fragment: nil,
          buffering_stopped: false,
          truncated: false
        )
      end

      def retry_connection(uri, error, attempts, deadline)
        delay = CONNECT_RETRY_DELAYS.fetch(attempts)
        attempt = attempts + 1
        Rails.logger.info(
          "[StreamingPageFetcher] Connection failed; retrying " \
          "host=#{uri.host} attempt=#{attempt}/#{CONNECT_RETRIES} error=#{error.class}"
        )
        @sleeper.sleep([delay, deadline.remaining].min)
        deadline.check!
      end

      def perform(uri, state, referer:, no_cache:)
        TorHttpClient.get(
          uri,
          headers: request_headers(uri, referer, no_cache),
          timeout: IO_TIMEOUT,
          max_retries: HTTP_MAX_RETRIES,
          stream_body: true,
          follow_redirects: false,
          tor_proxy_host: @request_profile.tor_proxy_host
        ) do |chunk|
          consume(chunk, state)
        end
      end

      def request_headers(uri, referer, no_cache)
        headers = @request_profile.headers(referer: referer)
        cookie = @cookie_jar.header_for(uri)
        headers["Cookie"] = cookie if cookie.present?
        add_no_cache_headers(headers) if no_cache
        headers
      end

      def add_no_cache_headers(headers)
        headers["Cache-Control"] = "no-cache"
        headers["Pragma"] = "no-cache"
      end

      def consume(chunk, state)
        return mark_truncated(chunk, state) if state.buffering_stopped

        append_chunk(chunk, state)
      end

      def mark_truncated(chunk, state)
        state.truncated = true if chunk.present?
      end

      def append_chunk(chunk, state)
        value = chunk.to_s
        remaining_bytes = MAX_BYTES - state.bytes_received
        state.body << value.byteslice(0, remaining_bytes) if remaining_bytes.positive?
        state.truncated = true if value.bytesize > remaining_bytes
        state.bytes_received += value.bytesize
        state.response_from_fragment = fragment_response(chunk) if state.truncated
        state.buffering_stopped = state.bytes_received >= MAX_BYTES
      end

      def fragment_response(chunk)
        chunk.http_response if chunk.respond_to?(:http_response)
      end
    end
  end
end
