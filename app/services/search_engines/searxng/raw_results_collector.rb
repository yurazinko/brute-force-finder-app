# frozen_string_literal: true

module SearchEngines
  module Searxng
    class RawResultsCollector < BaseRawResultsCollector
      private

      def client_classes = [Api::TorClient]
    end
  end
end
