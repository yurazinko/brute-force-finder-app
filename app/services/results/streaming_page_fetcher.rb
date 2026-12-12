# frozen_string_literal: true

require "uri"
require "timeout"

module Results
  class StreamingPageFetcher
    MAX_BYTES = Results::PageFetcher::MAX_BODY_SIZE
    REQUEST_IO_TIMEOUT = 5
    TOTAL_DEADLINE_SECONDS = 15

    class FetchDeadlineExceeded < StandardError; end
    CAPTCHA_PREFIX_BYTES = 32_768
    MAX_REDIRECTS = 3

    StreamState = Struct.new(
      :html_content,
      :bytes_received,
      :detected_captcha,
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

    def fetch
      @deadline = monotonic_now + TOTAL_DEADLINE_SECONDS
      html_content, captcha, truncated = fetch_stream
      return captcha_result if captcha

      extracted_page_result(html_content, truncated)
    rescue StandardError => e
      log_fetch_failure(e)
      error_result
    end

    private

    def fetch_stream
      Timeout.timeout(TOTAL_DEADLINE_SECONDS, FetchDeadlineExceeded) { stream_page_content(@url) }
    end

    def captcha_result
      Results::PageFetcher::FetchResult.new(text: "", status: :captcha)
    end

    def extracted_page_result(html_content, truncated)
      extraction = Results::MainContentExtractor.call(html_content, url: @url)
      Results::PageFetcher::FetchResult.new(
        text: extraction.text,
        status: extraction_status(extraction, truncated),
        extraction_source: extraction.source,
        truncated: truncated
      )
    end

    def log_fetch_failure(error)
      Rails.logger.warn("[StreamingPageFetcher] Failed to fetch #{@url}: #{error.message}")
    end

    def error_result = Results::PageFetcher::FetchResult.new(text: "", status: :error)

    def extraction_status(extraction, truncated)
      return :extraction_failed if extraction.failed?
      return :degraded if truncated || extraction.degraded?

      :verified
    end

    def stream_page_content(current_url, redirects_remaining = MAX_REDIRECTS)
      check_deadline!
      raise "Too many HTTP redirects" if redirects_remaining.negative?
      raise "SSRF blocked: unsafe URL destination (#{current_url})" unless Results::SafeUrlValidator.safe?(current_url)

      uri = URI.parse(current_url)
      state = initial_stream_state
      response = perform_stream_request(uri, state) || state.response_from_fragment

      return follow_redirect(uri, response, redirects_remaining) if redirect_response?(response)

      [state.html_content, state.detected_captcha || captcha_response?(response), state.truncated]
    end

    def initial_stream_state
      StreamState.new(
        html_content: +"",
        bytes_received: 0,
        detected_captcha: false,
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

        # HTTParty 0.17+ yields a ResponseFragment exposing its HTTP response.
        # Capture that metadata before breaking so redirects/status are retained.
        break if process_chunk(chunk, state) == :break
      end
    end

    def process_chunk(chunk, state)
      check_deadline!
      append_chunk(chunk.to_s, state)

      if captcha_prefix_detected?(state.html_content)
        state.detected_captcha = true
        return stop_or_pause(chunk, state)
      end

      return unless state.truncated

      stop_or_pause(chunk, state)
    end

    def append_chunk(chunk_text, state)
      remaining_bytes = MAX_BYTES - state.bytes_received
      state.html_content << chunk_text.byteslice(0, remaining_bytes) if remaining_bytes.positive?
      state.bytes_received += chunk_text.bytesize
      state.truncated = true if state.bytes_received >= MAX_BYTES
    end

    def captcha_prefix_detected?(html_content)
      captcha_prefix = html_content.byteslice(0, CAPTCHA_PREFIX_BYTES).to_s
      captcha_prefix.match?(Results::PageFetcher::CAPTCHA_REGEX)
    end

    def stop_or_pause(chunk, state)
      state.response_from_fragment = fragment_http_response(chunk)
      return :break if state.response_from_fragment

      state.buffering_stopped = true
      nil
    end

    def follow_redirect(uri, response, redirects_remaining)
      redirect_url = URI.join(uri, response_header(response, "location")).to_s
      stream_page_content(redirect_url, redirects_remaining - 1)
    end

    def fragment_http_response(chunk)
      chunk.http_response if chunk.respond_to?(:http_response)
    end

    def response_header(response, name)
      return unless response

      if response.respond_to?(:headers)
        response.headers[name]
      else
        response[name]
      end
    end

    def redirect_response?(response)
      response && response.code.to_i.in?([301, 302, 303, 307, 308]) && response_header(response, "location").present?
    end

    def captcha_response?(response)
      return false unless response

      status = response.code.to_i
      return true if [403, 429, 503].include?(status)

      response_header(response, "server").to_s.downcase.include?("cloudflare") && status != 200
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
        "Accept" => "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "Accept-Language" => "en-US,en;q=0.9"
      }
    end
  end
end
