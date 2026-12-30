# frozen_string_literal: true

module Results
  module PageFetching
    module ProxySelector
      DEFAULT_HOSTS = "tor_1"

      def self.pick(configured_hosts = nil)
        hosts = (configured_hosts || ENV.fetch("TOR_PROXY_HOSTS", DEFAULT_HOSTS))
                .to_s.split(",").filter_map { |host| host.strip.presence }
        hosts.sample || DEFAULT_HOSTS
      end
    end
  end
end
