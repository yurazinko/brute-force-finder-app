# frozen_string_literal: true

require "nokogiri"

module Results
  module ContentExtraction
    class SemanticPageFallback
      RELATED_HEADING = BoilerplateRemover::RELATED_HEADING
      BOILERPLATE_SELECTORS = BoilerplateRemover::SELECTORS
      GUARDED_SELECTORS = BoilerplateRemover::GUARDED_SELECTORS
      HIDDEN_STYLE = BoilerplateRemover::HIDDEN_STYLE
      BOILERPLATE_CLASS_OR_ID = BoilerplateRemover::IDENTIFIER_PATTERN
      DOMINANT_RATIO = DomMetrics::DOMINANT_RATIO
      LINK_HEAVY_RATIO = DomMetrics::LINK_HEAVY_RATIO
      MIN_UNIT_RATIO = ContentCandidateSelector::MIN_UNIT_RATIO
      UNIT_SELECTORS = ContentCandidateSelector::UNIT_SELECTORS
      BLOCK_TAGS = TextSerializer::BLOCK_TAGS
      Measure = DomMetrics::Measure
      NodeMetrics = DomMetrics

      def self.call(html, url: nil)
        new(html, url: url).call
      end

      def initialize(html, url: nil)
        @html = html.to_s
        @url = url
      end

      def call
        document = Nokogiri::HTML5(@html)
        BoilerplateRemover.call(document)
        candidate = ContentCandidateSelector.call(document)
        return unless candidate

        text = TextSerializer.call(candidate)
        Results::KeywordMatcher.normalize(text).presence
      rescue LoadError, StandardError => e
        Rails.logger.warn("[SemanticPageFallback] Extraction failed for #{@url}: #{e.class}: #{e.message}")
        nil
      end
    end
  end
end
