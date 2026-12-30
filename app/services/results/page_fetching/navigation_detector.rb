# frozen_string_literal: true

require "nokogiri"

module Results
  module PageFetching
    class NavigationDetector
      Navigation = Struct.new(:url, :delay, :source, keyword_init: true)

      MAX_META_REFRESH_DELAY = 5.0
      JAVASCRIPT_REDIRECT_PATTERNS = [
        /(?:window|document|top)\s*\.\s*location(?:\s*\.\s*href)?\s*=\s*["']([^"']+)["']/i,
        /\blocation(?:\s*\.\s*href)?\s*=\s*["']([^"']+)["']/i,
        /(?:window|document|top)?\s*\.?\s*location\s*\.\s*(?:replace|assign)\s*\(\s*["']([^"']+)["']\s*\)/i
      ].freeze

      def self.call(body, refresh_header: nil)
        new(body, refresh_header: refresh_header).call
      end

      def initialize(body, refresh_header: nil)
        @body = body.to_s
        @refresh_header = refresh_header
      end

      def call
        document = parse_document
        return unless document

        header_refresh_navigation || meta_refresh_navigation(document) || javascript_navigation(document)
      end

      private

      def parse_document
        Nokogiri::HTML(@body)
      rescue Nokogiri::SyntaxError
        nil
      end

      def header_refresh_navigation
        refresh_navigation(@refresh_header, source: :refresh_header)
      end

      def meta_refresh_navigation(document)
        meta = document.css("meta[http-equiv]").find { |node| node["http-equiv"].to_s.casecmp?("refresh") }
        return unless meta

        refresh_navigation(meta["content"], source: :meta_refresh)
      end

      def refresh_navigation(value, source:)
        match = value.to_s.match(/\A\s*(\d+(?:\.\d+)?)\s*;\s*url\s*=\s*(.+?)\s*\z/i)
        return unless match

        delay = match[1].to_f
        return if delay > MAX_META_REFRESH_DELAY

        navigation_for(match[2], delay: delay, source: source)
      end

      def javascript_navigation(document)
        return unless LoadingDetector.temporary_shell?(document)

        document.css("script:not([src])").each do |script|
          target = javascript_redirect_target(script.text)
          return navigation_for(target, source: :javascript) if target.present?
        end
        nil
      end

      def javascript_redirect_target(script)
        JAVASCRIPT_REDIRECT_PATTERNS.each do |pattern|
          match = script.match(pattern)
          return decode_javascript_url(match[1]) if match
        end
        nil
      end

      def decode_javascript_url(value)
        value.to_s.gsub("\\/", "/").gsub(/\\u002f/i, "/").strip
      end

      def navigation_for(url, source:, delay: 0.0)
        target = url.to_s.strip.sub(/\A["']/, "").sub(/["']\z/, "").strip
        return if target.blank? || target.match?(/\A(?:javascript|data):/i)

        Navigation.new(url: target, delay: delay, source: source)
      end
    end
  end
end
