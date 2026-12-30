# frozen_string_literal: true

module Results
  module ContentExtraction
    class DomMetrics
      Measure = Struct.new(:text, :links, :paragraphs, :h1s, keyword_init: true)

      DOMINANT_RATIO = 0.6
      LINK_HEAVY_RATIO = 0.5

      def self.normalized_length(value)
        value.to_s.gsub(/[\s\u00a0]+/, " ").strip.length
      end

      def initialize
        @measures = {}
        @page = Measure.new(text: 0, links: 0, paragraphs: 0, h1s: 0)
      end

      def measure_page(document)
        body = document.at_css("body")
        @page = body ? measure(body) : empty_measure
      end

      delegate :normalized_length, to: :class

      def page_content_wrapper?(node)
        record = @measures[node.pointer_id]
        return false unless record && @page.text.positive?
        return false if record.text < @page.text * DOMINANT_RATIO

        sufficient_content_share?(record)
      end

      private

      def empty_measure
        Measure.new(text: 0, links: 0, paragraphs: 0, h1s: 0)
      end

      def measure(node)
        totals = {
          text: 0,
          links: 0,
          paragraphs: node.name == "p" ? 1 : 0,
          h1s: node.name == "h1" ? 1 : 0
        }
        node.children.each { |child| accumulate_child(child, totals) }
        build_measure(node, totals)
      end

      def accumulate_child(child, totals)
        if child.text?
          totals[:text] += self.class.normalized_length(child.text)
        elsif child.element?
          child_measure = measure(child)
          totals[:text] += child_measure.text
          totals[:links] += child_measure.links
          totals[:paragraphs] += child_measure.paragraphs
          totals[:h1s] += child_measure.h1s
        end
      end

      def build_measure(node, totals)
        record = Measure.new(
          text: totals[:text],
          links: node.name == "a" ? totals[:text] : totals[:links],
          paragraphs: totals[:paragraphs],
          h1s: totals[:h1s]
        )
        @measures[node.pointer_id] = record
      end

      def sufficient_content_share?(record)
        if @page.h1s.positive?
          record.h1s.positive?
        elsif @page.paragraphs.positive?
          record.paragraphs >= (@page.paragraphs * DOMINANT_RATIO).ceil
        else
          record.links < record.text * LINK_HEAVY_RATIO
        end
      end
    end
  end
end
