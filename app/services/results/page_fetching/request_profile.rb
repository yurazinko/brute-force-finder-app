# frozen_string_literal: true

module Results
  module PageFetching
    class RequestProfile
      DEFAULT_ACCEPT = "text/html,application/xhtml+xml,application/xml;q=0.9," \
                       "text/plain;q=0.8,*/*;q=0.7"

      attr_reader :tor_proxy_host

      def initialize(user_agent: nil, proxy_hosts: nil)
        @user_agent = user_agent.presence || RequestIdentity.user_agent
        @tor_proxy_host = PageFetching::ProxySelector.pick(proxy_hosts)
      end

      def headers(referer: nil)
        request_headers = RequestIdentity.headers(accept: DEFAULT_ACCEPT).merge("User-Agent" => @user_agent)
        request_headers["Referer"] = referer if referer.present?
        request_headers
      end
    end
  end
end
