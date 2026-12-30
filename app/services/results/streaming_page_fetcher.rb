# frozen_string_literal: true

module Results
  class StreamingPageFetcher
    MAX_BYTES = PageFetching::Request::MAX_BYTES
    REQUEST_IO_TIMEOUT = PageFetching::Request::IO_TIMEOUT
    TOTAL_DEADLINE_SECONDS = PageFetching::Session::TOTAL_DEADLINE_SECONDS
    MAX_REDIRECTS = PageFetching::Session::MAX_REDIRECTS
    MAX_LOADING_RETRIES = PageFetching::Session::MAX_LOADING_RETRIES
    LOADING_RETRY_DELAYS = PageFetching::Session::LOADING_RETRY_DELAYS
    HTTP_MAX_RETRIES = PageFetching::Request::HTTP_MAX_RETRIES
    HTTP_CONNECT_RETRIES = PageFetching::Request::CONNECT_RETRIES
    HTTP_CONNECT_RETRY_DELAYS = PageFetching::Request::CONNECT_RETRY_DELAYS
    CONNECT_RETRYABLE_ERRORS = PageFetching::Request::CONNECT_RETRYABLE_ERRORS
    FetchDeadlineExceeded = PageFetching::FetchDeadlineExceeded
    UnsafeUrlError = PageFetching::UnsafeUrlError
    StreamState = PageFetching::Request::State

    def self.fetch_and_match(url, **_options)
      new(url).fetch
    end

    def initialize(url, sleeper: Kernel, **_legacy_options)
      @session = PageFetching::Session.new(url, sleeper: sleeper)
    end

    def fetch
      @session.call
    end

    private

    def successful_response?(response, body)
      PageFetching::ResultBuilder.successful_response?(response, body)
    end
  end
end
