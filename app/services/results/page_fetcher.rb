# frozen_string_literal: true

module Results
  class PageFetcher
    MAX_BODY_SIZE = PageFetching::Request::MAX_BYTES
    CAPTCHA_INDICATORS = PageFetching::ChallengeDetector::CAPTCHA_INDICATORS
    CAPTCHA_REGEX = PageFetching::ChallengeDetector::CAPTCHA_REGEX

    USER_AGENT = RequestIdentity.user_agent.freeze
    USER_AGENTS = [USER_AGENT].freeze

    PERMANENT_HTTP_STATUSES = [400, 401, 404, 410, 451].freeze

    FetchResult = Struct.new(
      :text, :status, :extraction_source, :truncated, :status_code, :content_type,
      :permanent, :retry_after, :captcha_reason,
      keyword_init: true
    ) do
      def permanent? = status == :error && (permanent == true || PERMANENT_HTTP_STATUSES.include?(status_code))
      def captcha_detected? = status == :captcha
      def error? = %i[error extraction_failed unsupported_content_type].include?(status)
      def extraction_failed? = status == :extraction_failed
      def degraded? = status == :degraded
      def verified? = status == :verified
    end

    def self.fetch(url, keyword_groups: [])
      Results::StreamingPageFetcher.fetch_and_match(url, keyword_groups: keyword_groups)
    end

    def initialize(url)
      @url = url
    end

    def fetch(keyword_groups: [])
      self.class.fetch(@url, keyword_groups: keyword_groups)
    end
  end
end
