# frozen_string_literal: true

module Results
  module ContentExtraction
    class MainContentExtractor
      Extraction = Struct.new(:text, :quality, :mode, :source, keyword_init: true) do
        def primary? = quality == :primary
        def degraded? = quality == :degraded
        def failed? = quality == :failed
      end

      def self.call(html, url: nil)
        new(html, url: url).call
      end

      def initialize(html, url: nil)
        @html = html.to_s
        @url = url
      end

      def call
        extract_with_nokodown || semantic_fallback || failed_extraction
      rescue StandardError => e
        Rails.logger.warn("[MainContentExtractor] Extraction failed for #{@url}: #{e.class}: #{e.message}")
        failed_extraction
      end

      private

      def extract_with_nokodown
        extracted = nokodown_result
        return unless extracted && supported_nokodown_mode?(extracted.mode)

        build_nokodown_extraction(extracted)
      rescue LoadError, StandardError => e
        log_nokodown_failure(e)
        nil
      end

      def nokodown_result
        require "nokodown"
        Nokodown.extract(@html, url: @url, main_content: true, images: false, links: false, title: false)
      end

      def supported_nokodown_mode?(mode)
        %i[article page].include?(mode.to_s.downcase.to_sym)
      end

      def build_nokodown_extraction(extracted)
        text = normalize_text(extracted.markdown)
        return if text.blank?

        Extraction.new(text: text, quality: :primary, mode: extracted.mode.to_s.downcase.to_sym, source: :nokodown)
      end

      def log_nokodown_failure(error)
        Rails.logger.warn("[MainContentExtractor] Nokodown unavailable for #{@url}: #{error.class}: #{error.message}")
      end

      def semantic_fallback
        extracted_text = SemanticPageFallback.call(@html, url: @url)
        return if extracted_text.blank?

        text = normalize_text(extracted_text)
        return if text.blank?

        Extraction.new(text: text, quality: :degraded, mode: :semantic_fallback, source: :semantic_fallback)
      end

      # Preserve punctuation that is part of searchable identifiers.
      def normalize_text(value)
        text = value.to_s
                    .gsub(/!\[[^\]]*\]\([^)]*\)/, " ")
                    .gsub(/\[([^\]]+)\]\([^)]*\)/, '\1')
                    .gsub(/^\s{0,3}\#{1,6}\s+/, " ")
                    .gsub(/^\s{0,3}>\s?/, " ")
                    .gsub(/^\s{0,3}(?:[-+*]|\d+[.)])\s+/, " ")
                    .delete("`")
                    .gsub(/[\s\u00a0]+/, " ")
                    .strip

        Results::KeywordMatcher.normalize(text)
      end

      def failed_extraction
        Extraction.new(text: "", quality: :failed, mode: :none, source: :none)
      end
    end
  end
end
