# frozen_string_literal: true

require "uri"
require "timeout"

module Results
  class StreamingPageFetcher # rubocop:disable Metrics/ClassLength
    MAX_BYTES = Results::PageFetcher::MAX_BODY_SIZE
    # Tor circuits can be slow even when the destination is healthy. Keep requests
    # bounded, but avoid treating normal Tor latency as an immediate access failure.
    REQUEST_IO_TIMEOUT = 12
    TOTAL_DEADLINE_SECONDS = 45
    MAX_REDIRECTS = 3

    class FetchDeadlineExceeded < StandardError; end

    StreamState = Struct.new(
      :body,
      :bytes_received,
      :response_from_fragment,
      :buffering_stopped,
      :truncated,
      keyword_init: true
    )

    def self.fetch_and_match(url, **_options)
      # Accept legacy keyword_groups callers, but finish extraction before any
      # keyword matching can happen.
      new(url).fetch
    end

    def initialize(url, **_legacy_options)
      @url = url
      @request_profile = HttpRequestProfile.new
    end

    # Raised for URLs we must never request (private/internal destinations). Permanent.
    class UnsafeUrlError < StandardError; end

    def fetch
      @deadline = monotonic_now + TOTAL_DEADLINE_SECONDS
      body, response, truncated = fetch_stream
      captcha_reason = CloudflareChallengeDetector.reason(response, body)
      return captcha_result(response, captcha_reason) if captcha_reason
      return http_error_result(response) unless successful_response?(response, body)

      extract_response_body(body, response, truncated)
    rescue UnsafeUrlError, Addressable::URI::InvalidURIError, URI::InvalidURIError => e
      log_fetch_failure(e)
      empty_fetch_result(:error, nil, permanent: true)
    rescue StandardError => e
      log_fetch_failure(e)
      error_result
    end

    private

    def fetch_stream
      Timeout.timeout(TOTAL_DEADLINE_SECONDS, FetchDeadlineExceeded) { stream_page_content(@url) }
    end

    def stream_page_content(current_url, redirects_remaining = MAX_REDIRECTS, referer: nil)
      check_deadline!
      raise "Too many HTTP redirects" if redirects_remaining.negative?
      unless Results::SafeUrlValidator.safe?(current_url)
        raise UnsafeUrlError, "SSRF blocked: unsafe URL destination (#{current_url})"
      end

      uri = URI.parse(Addressable::URI.parse(current_url).normalize.to_s)
      state = initial_stream_state
      response = perform_stream_request(uri, state, referer) || state.response_from_fragment

      return follow_redirect(uri, response, redirects_remaining) if redirect_response?(response)

      [state.body, response, state.truncated]
    end

    def initial_stream_state
      StreamState.new(
        body: +"",
        bytes_received: 0,
        response_from_fragment: nil,
        buffering_stopped: false,
        truncated: false
      )
    end

    def perform_stream_request(uri, state, referer)
      Results::TorHttpClient.get(
        uri,
        headers: @request_profile.headers(referer: referer),
        timeout: REQUEST_IO_TIMEOUT,
        stream_body: true,
        follow_redirects: false,
        tor_proxy_host: @request_profile.tor_proxy_host
      ) do |chunk|
        if state.buffering_stopped
          state.truncated = true if chunk.present?
          next
        end

        append_chunk(chunk, state)
      end
    end

    def append_chunk(chunk, state)
      chunk_text = chunk.to_s
      remaining_bytes = MAX_BYTES - state.bytes_received
      state.body << chunk_text.byteslice(0, remaining_bytes) if remaining_bytes.positive?
      state.truncated = true if chunk_text.bytesize > remaining_bytes
      state.bytes_received += chunk_text.bytesize
      state.response_from_fragment = fragment_http_response(chunk) if state.truncated
      state.buffering_stopped = state.bytes_received >= MAX_BYTES
    end

    def follow_redirect(uri, response, redirects_remaining)
      location = response_header(response, "location")
      redirect_uri = URI.parse(Addressable::URI.join(uri.to_s, location.to_s).normalize.to_s)
      referer = RedirectReferrer.for(uri, redirect_uri)
      stream_page_content(redirect_uri.to_s, redirects_remaining - 1, referer: referer)
    end

    def fragment_http_response(chunk)
      chunk.http_response if chunk.respond_to?(:http_response)
    end

    def response_header(response, name)
      return unless response

      ResponseHeader.read(response, name)
    end

    def redirect_response?(response)
      response && response.code.to_i.in?([301, 302, 303, 307, 308]) &&
        response_header(response, "location").present?
    end

    def successful_response?(response, body)
      return !body.to_s.empty? if response.equal?(nil)

      response.code.to_i.between?(200, 299)
    end

    def extract_response_body(body, response, truncated)
      partial_response = response&.code.to_i == 206
      StreamingPageBodyProcessor.call(body, url: @url, response: response, truncated: truncated || partial_response)
    end

    def captcha_result(response, reason)
      log_response_status("Cloudflare challenge", response, reason)
      empty_fetch_result(:captcha, response, captcha_reason: reason)
    end

    def http_error_result(response)
      log_response_status("HTTP error", response)
      empty_fetch_result(:error, response)
    end

    def log_response_status(label, response, reason = nil)
      host = fetch_host
      details = [
        "host=#{host}",
        "proxy=#{@request_profile.tor_proxy_host}",
        "status=#{response&.code}",
        "server=#{response_header(response, 'server')}",
        "cf_ray=#{response_header(response, 'cf-ray')}",
        "retry_after=#{response_header(response, 'retry-after')}",
        ("reason=#{reason}" if reason)
      ].compact.join(" ")
      Rails.logger.info("[StreamingPageFetcher] #{label}: #{details}")
    end

    def error_result
      empty_fetch_result(:error)
    end

    def empty_fetch_result(status, response = nil, permanent: false, captcha_reason: nil)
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
      host = fetch_host
      Rails.logger.warn(
        "[StreamingPageFetcher] Failed to fetch host=#{host} proxy=#{@request_profile.tor_proxy_host}: " \
        "#{error.class}: #{error.message}"
      )
    end

    def fetch_host
      Addressable::URI.parse(@url).host || "unknown"
    rescue Addressable::URI::InvalidURIError, URI::InvalidURIError
      "invalid"
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def check_deadline!
      raise FetchDeadlineExceeded, "Total page-fetch deadline exceeded" if monotonic_now >= @deadline
    end
  end
end
