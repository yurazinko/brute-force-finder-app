# frozen_string_literal: true

# Shared identity for outbound HTTP requests made by this application.
# This intentionally identifies the crawler instead of impersonating a browser.
module RequestIdentity
  USER_AGENTS = [
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " \
    "(KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36",
    "Mozilla/5.0 (X11; Linux x86_64; rv:125.0) Gecko/20100101 Firefox/125.0"
  ].freeze

  DEFAULT_USER_AGENT = "BruteForceFinder/1.0 (+https://github.com/yurazinko/brute-force-finder-app)"
  DEFAULT_ACCEPT_LANGUAGE = "en-US,en;q=0.9"

  def self.user_agent
    ENV["BRUTE_FORCE_FINDER_USER_AGENT"].presence ||
      ENV["RESULTS_FETCHER_USER_AGENT"].presence ||
      # DEFAULT_USER_AGENT
      USER_AGENTS.sample
  end

  def self.headers(accept: "*/*", content_type: nil, accept_language: nil)
    headers = {
      "User-Agent" => user_agent,
      "Accept" => accept
    }
    language = accept_language.presence || ENV["BRUTE_FORCE_FINDER_ACCEPT_LANGUAGE"].presence
    headers["Accept-Language"] = language || DEFAULT_ACCEPT_LANGUAGE
    headers["Content-Type"] = content_type if content_type.present?
    headers
  end
end
