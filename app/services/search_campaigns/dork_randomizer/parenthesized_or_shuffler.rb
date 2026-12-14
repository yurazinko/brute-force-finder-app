# frozen_string_literal: true

module SearchCampaigns
  class DorkRandomizer
    class ParenthesizedOrShuffler
      def self.call(query)
        new(query).call
      end

      def initialize(query)
        @query = query
      end

      def call
        output = +""
        index = 0
        index = append_next_segment(output, index) while index < @query.length
        TopLevelOrSplitter.shuffle(output)
      end

      private

      def append_next_segment(output, index)
        char = @query[index]
        return append_quoted_segment(output, index) if quote_character?(char)
        return append_parenthesized_segment(output, index) if char == "("

        output << char
        index + 1
      end

      def append_quoted_segment(output, index)
        finish = quoted_end(index)
        output << @query[index..finish]
        finish + 1
      end

      def append_parenthesized_segment(output, index)
        finish = matching_parenthesis(index)
        return append_unclosed_group(output, index) unless finish

        inner = @query[(index + 1)...finish]
        output << "(" << self.class.call(inner) << ")"
        finish + 1
      end

      def append_unclosed_group(output, index)
        output << @query[index..]
        @query.length
      end

      def matching_parenthesis(opening_index)
        depth = 0
        index = opening_index
        while index < @query.length
          index, depth, matched = inspect_character(index, depth)
          return index if matched
        end
        nil
      end

      def inspect_character(index, depth)
        char = @query[index]
        return [skip_quoted_segment(index), depth, false] if quote_character?(char)

        depth += 1 if char == "("
        depth -= 1 if char == ")"
        return [index, depth, true] if char == ")" && depth.zero?

        [index + 1, depth, false]
      end

      def skip_quoted_segment(index)
        quoted_end(index) + 1
      end

      def quoted_end(opening_index)
        quote = @query[opening_index]
        index = opening_index + 1
        escaped = false
        while index < @query.length
          char = @query[index]
          return index if char == quote && !escaped

          char == "\\" && !escaped
          escaped = false unless char == "\\"
          index += 1
        end
        @query.length - 1
      end

      def quote_character?(char)
        ['"', "'"].include?(char)
      end
    end
  end
end
