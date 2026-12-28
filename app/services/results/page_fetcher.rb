# frozen_string_literal: true

module Results
  class PageFetcher
    MAX_BODY_SIZE = 2 * 1024 * 1024

    # Only distinctive Cloudflare interstitial markers belong here. Generic
    # JavaScript notices, challenge-platform asset URLs, and CAPTCHA widgets can
    # appear on otherwise usable pages and must not classify a response as CAPTCHA.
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

    # Identify the crawler honestly instead of rotating stale browser identities.
    # Operators can supply a descriptive contact URL via RESULTS_FETCHER_USER_AGENT.
    USER_AGENT = "Mozilla/5.0 (compatible; BruteForceFinder/1.0; " \
                 "+https://github.com/yurazinko/brute-force-finder-app)"
    # Keep the former plural constant available to existing callers.
    USER_AGENTS = [USER_AGENT].freeze

    # HTTP statuses that will not change on a retry (gone / invalid / needs login).
    PERMANENT_HTTP_STATUSES = [400, 401, 404, 410, 451].freeze

    FetchResult = Struct.new(
      :text, :status, :extraction_source, :truncated, :status_code, :content_type,
      :permanent, :retry_after, :captcha_reason,
      keyword_init: true
    ) do
      # An error that retrying cannot fix: dead page, or a URL we refuse to / cannot fetch.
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
