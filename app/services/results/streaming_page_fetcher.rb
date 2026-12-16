# frozen_string_literal: true

require "uri"
require "timeout"

module Results
  class StreamingPageFetcher
    MAX_BYTES = Results::PageFetcher::MAX_BODY_SIZE
    REQUEST_IO_TIMEOUT = 5
    TOTAL_DEADLINE_SECONDS = 15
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
    end

    # Raised for URLs we must never request (private/internal destinations). Permanent.
    class UnsafeUrlError < StandardError; end

    def fetch
      @deadline = monotonic_now + TOTAL_DEADLINE_SECONDS
      body, response, truncated = fetch_stream
      return captcha_result(response) if captcha_response?(response, body)
      return http_error_result(response) unless successful_response?(response)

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

    def stream_page_content(current_url, redirects_remaining = MAX_REDIRECTS)
      check_deadline!
      raise "Too many HTTP redirects" if redirects_remaining.negative?
      unless Results::SafeUrlValidator.safe?(current_url)
        raise UnsafeUrlError, "SSRF blocked: unsafe URL destination (#{current_url})"
      end

      uri = URI.parse(Addressable::URI.parse(current_url).normalize.to_s)
      state = initial_stream_state
      response = perform_stream_request(uri, state) || state.response_from_fragment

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

    def perform_stream_request(uri, state)
      Results::TorHttpClient.get(
        uri,
        headers: headers,
        timeout: REQUEST_IO_TIMEOUT,
        stream_body: true,
        follow_redirects: false
      ) do |chunk|
        next if state.buffering_stopped

        break if append_chunk(chunk, state) == :break
      end
    end

    def append_chunk(chunk, state)
      chunk_text = chunk.to_s
      remaining_bytes = MAX_BYTES - state.bytes_received
      state.body << chunk_text.byteslice(0, remaining_bytes) if remaining_bytes.positive?
      state.bytes_received += chunk_text.bytesize
      state.truncated = true if state.bytes_received >= MAX_BYTES

      return unless state.truncated

      state.response_from_fragment = fragment_http_response(chunk)
      state.buffering_stopped = state.response_from_fragment.nil?
      :break
    end

    def follow_redirect(uri, response, redirects_remaining)
      location = response_header(response, "location")
      redirect_url = Addressable::URI.join(uri.to_s, location.to_s).to_s
      stream_page_content(redirect_url, redirects_remaining - 1)
    end

    def fragment_http_response(chunk)
      chunk.http_response if chunk.respond_to?(:http_response)
    end

    def response_header(response, name)
      return unless response

      headers = response.respond_to?(:headers) ? response.headers : response
      headers[name] || headers[name.downcase] || headers[name.upcase]
    end

    def redirect_response?(response)
      response && response.code.to_i.in?([301, 302, 303, 307, 308]) &&
        response_header(response, "location").present?
    end

    def successful_response?(response)
      return true unless response

      response.code.to_i.between?(200, 299)
    end

    def captcha_response?(response, body)
      challenge_header = response_header(response, "cf-mitigated").to_s.casecmp("challenge").zero?
      return true if challenge_header
      return false if body.to_s.empty?

      marker_present = body.to_s.match?(Results::PageFetcher::CAPTCHA_REGEX)
      return false unless marker_present

      status = response&.code.to_i
      # A 2xx page is content, not a block. Cloudflare's JS-detections beacon
      # (/cdn-cgi/challenge-platform/...) is embedded in ordinary 200 pages.
      return false if status.between?(200, 299)

      cloudflare = response_header(response, "server").to_s.downcase.include?("cloudflare")
      blocked_status = [403, 429, 503].include?(status)
      blocked_status || cloudflare
    end

    def extract_response_body(body, response, truncated)
      StreamingPageBodyProcessor.call(body, url: @url, response: response, truncated: truncated)
    end

    def captcha_result(response)
      empty_fetch_result(:captcha, response)
    end

    def http_error_result(response)
      empty_fetch_result(:error, response)
    end

    def error_result
      empty_fetch_result(:error)
    end

    def empty_fetch_result(status, response = nil, permanent: false)
      PageFetcher::FetchResult.new(
        text: "",
        status: status,
        status_code: response&.code&.to_i,
        permanent: permanent
      )
    end

    def log_fetch_failure(error)
      Rails.logger.warn("[StreamingPageFetcher] Failed to fetch #{@url}: #{error.class}: #{error.message}")
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def check_deadline!
      raise FetchDeadlineExceeded, "Total page-fetch deadline exceeded" if monotonic_now >= @deadline
    end

    def headers
      {
        "User-Agent" => Results::PageFetcher::USER_AGENTS.sample,
        "Accept" => "text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.8",
        "Accept-Language" => "en-US,en;q=0.9"
      }
    end
  end
end
