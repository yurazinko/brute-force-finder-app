# frozen_string_literal: true

require "nokogiri"

module Results
  module PageFetching
    class LoadingDetector
      MAX_LOADING_TEXT_LENGTH = 240
      LOADING_PHRASES = /\b(?:
        loading|please\s+wait|one\s+moment|redirecting|
        preparing\s+(?:your\s+)?page|checking\s+your\s+browser|
        enable\s+javascript|javascript\s+is\s+required
      )\b/ix
      LOADER_IDENTIFIER = /(?:\A|[\s_-])(?:spinner|loader|loading|preloader)(?:\z|[\s_-])/i
      APP_ROOT_IDENTIFIER = /\A(?:app|root|__next|__nuxt|outlet|main-content)\z/i

      def self.call(body, content_type: nil)
        new(body, content_type: content_type).call
      end

      def self.temporary_shell?(document)
        new("").temporary_shell?(document)
      end

      def initialize(body, content_type: nil)
        @body = body.to_s
        @content_type = content_type.to_s
      end

      def call
        return true if @body.blank? && html_content_type?
        return false if @body.blank?

        document = parse_document
        document ? temporary_shell?(document) : false
      end

      def temporary_shell?(document)
        body = document.at_css("body") || document
        visible_text = visible_text_for(body)
        return false if visible_text.length > MAX_LOADING_TEXT_LENGTH

        loading_phrase?(visible_text) || loader_element?(body) || app_shell?(body, visible_text)
      end

      private

      def parse_document
        Nokogiri::HTML(@body)
      rescue Nokogiri::SyntaxError
        nil
      end

      def loading_phrase?(visible_text)
        visible_text.match?(LOADING_PHRASES)
      end

      def loader_element?(body)
        body.css("[class], [id], [aria-busy]").any? do |node|
          identifiers = [node["class"], node["id"], node["aria-busy"]].compact.join(" ")
          identifiers.match?(LOADER_IDENTIFIER) || node["aria-busy"].to_s.casecmp?("true")
        end
      end

      def app_shell?(body, visible_text)
        return false unless visible_text.length <= 40

        root = body.css("[id], [data-reactroot]").any? do |node|
          node["id"].to_s.match?(APP_ROOT_IDENTIFIER) || !node.attribute("data-reactroot").nil?
        end
        !!(root && body.at_css("script"))
      end

      def visible_text_for(body)
        clone = body.dup
        clone.css("script, style, noscript, template, svg, iframe, nav, footer").remove
        clone.text.to_s.gsub(/[\s\u00a0]+/, " ").strip
      end

      def html_content_type?
        @content_type.downcase.include?("html")
      end
    end
  end
end
