# frozen_string_literal: true

require "httparty"

module Results
  module PageFetching
    class TorHttpClient
      include HTTParty

      connection_adapter TorSocksConnectionAdapter
    end
  end
end
