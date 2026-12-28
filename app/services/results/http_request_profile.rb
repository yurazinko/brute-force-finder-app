# frozen_string_literal: true

module Results
  class HttpRequestProfile
    DEFAULT_ACCEPT = "text/html,application/xhtml+xml,application/xml;q=0.9," \
                     "text/plain;q=0.8,*/*;q=0.7"

    attr_reader :tor_proxy_host

    def initialize(user_agent: nil, proxy_hosts: nil)
      @user_agent = user_agent.presence || ENV["RESULTS_FETCHER_USER_AGENT"].presence || PageFetcher::USER_AGENT
      @tor_proxy_host = select_proxy_host(proxy_hosts || ENV.fetch("TOR_PROXY_HOSTS", "tor_1"))
    end

    def headers(referer: nil)
      request_headers = {
        "User-Agent" => @user_agent,
        "Accept" => DEFAULT_ACCEPT,
        "Accept-Language" => "en-US,en;q=0.9"
      }
      request_headers["Referer"] = referer if referer.present?
      request_headers
    end

    private

    def select_proxy_host(proxy_hosts)
      hosts = proxy_hosts.to_s.split(",").filter_map { |host| host.strip.presence }
      hosts.sample || "tor_1"
    end
  end
end
