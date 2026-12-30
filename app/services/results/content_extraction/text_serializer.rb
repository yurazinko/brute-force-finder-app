# frozen_string_literal: true

module Results
  module ContentExtraction
    class TextSerializer
      BLOCK_TAGS = %w[
        address article aside blockquote body br caption dd details dialog div dl dt
        fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hr li main nav
        ol option p pre section summary table tbody td tfoot th thead tr ul
      ].to_set.freeze

      def self.call(node)
        new.call(node)
      end

      def call(node)
        buffer = +""
        collect(node, buffer)
        buffer
      end

      private

      def collect(node, buffer)
        if node.text?
          buffer << node.text
        elsif node.element?
          append_element(node, buffer)
        end
      end

      def append_element(node, buffer)
        block = BLOCK_TAGS.include?(node.name)
        buffer << " " if block
        node.children.each { |child| collect(child, buffer) }
        buffer << " " if block
      end
    end
  end
end
