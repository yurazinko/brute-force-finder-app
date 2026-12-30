# frozen_string_literal: true

module Results
  module ContentExtraction
    class ContentCandidateSelector
      MIN_UNIT_RATIO = 0.2
      UNIT_SELECTORS = ["article", "[itemprop='itemListElement']"].freeze

      def self.call(document)
        new(document).call
      end

      def initialize(document)
        @document = document
      end

      def call
        root = @document.at_css("body")
        return unless root
        return if multiple_content_units?(root)

        DomTextScorer.call(root)
      end

      private

      def multiple_content_units?(root)
        UNIT_SELECTORS.any? { |selector| ambiguous_units?(root, selector) }
      end

      def ambiguous_units?(root, selector)
        units = root.css(selector).select { |unit| unit.ancestors(selector).empty? }
        sizes = units.filter_map { |unit| content_unit_size(unit) }
        largest = sizes.max.to_i
        sizes.many? { |size| size >= largest * MIN_UNIT_RATIO }
      end

      def content_unit_size(unit)
        length = unit.xpath(".//text()").sum { |text| DomMetrics.normalized_length(text.text) }
        length unless length.zero?
      end
    end
  end
end
