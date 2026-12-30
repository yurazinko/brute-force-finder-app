# frozen_string_literal: true

module Results
  module PageFetching
    class ReferrerPolicy
      def self.for(source_uri, destination_uri)
        new(source_uri, destination_uri).for_redirect
      end

      def initialize(source_uri, destination_uri)
        @source_uri = source_uri
        @destination_uri = destination_uri
      end

      def for_redirect
        return if https_downgrade?
        return sanitized_source_url if same_origin?

        source_origin
      end

      private

      def https_downgrade?
        @source_uri.scheme == "https" && @destination_uri.scheme == "http"
      end

      def same_origin?
        @source_uri.scheme == @destination_uri.scheme &&
          @source_uri.host.casecmp?(@destination_uri.host) &&
          @source_uri.port == @destination_uri.port
      end

      def sanitized_source_url
        @source_uri.dup.tap do |source|
          source.user = nil
          source.password = nil
          source.query = nil
          source.fragment = nil
        end.to_s
      end

      def source_origin
        default_port = (@source_uri.scheme == "https" && @source_uri.port == 443) ||
                       (@source_uri.scheme == "http" && @source_uri.port == 80)
        port = default_port ? "" : ":#{@source_uri.port}"
        "#{@source_uri.scheme}://#{@source_uri.host}#{port}/"
      end
    end
  end
end
