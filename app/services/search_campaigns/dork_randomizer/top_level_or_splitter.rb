# frozen_string_literal: true

module SearchCampaigns
  class DorkRandomizer
    class TopLevelOrSplitter
      def self.shuffle(text)
        alternatives = new(text).split
        return text if alternatives.size < 2

        alternatives.shuffle.join(" OR ")
      end

      def initialize(text)
        @text = text
        @depth = 0
      end

      def split
        alternatives = []
        current = +""
        index = 0
        index = append_next_token(index, alternatives, current) while index < @text.length
        alternatives << current.strip
      end

      private

      def append_next_token(index, alternatives, current)
        char = @text[index]
        return append_quoted_token(index, current) if quote_character?(char)
        return append_parenthesis(index, current, char) if parenthesis?(char)
        return split_alternative(index, alternatives, current) if top_level_or?(index)

        current << char
        index + 1
      end

      def append_quoted_token(index, current)
        finish = quoted_end(index)
        current << @text[index..finish]
        finish + 1
      end

      def append_parenthesis(index, current, char)
        @depth += 1 if char == "("
        @depth -= 1 if char == ")" && @depth.positive?
        current << char
        index + 1
      end

      def split_alternative(index, alternatives, current)
        alternatives << current.strip
        current.replace("")
        next_index = index + 2
        next_index += 1 while whitespace_at?(next_index)
        next_index
      end

      def top_level_or?(index)
        @depth.zero? && or_token_at?(index)
      end

      def or_token_at?(index)
        return false unless @text[index, 2]&.casecmp("OR")&.zero?

        before = index.zero? ? " " : @text[index - 1]
        after = @text[index + 2] || " "
        before.match?(/\s/) && after.match?(/\s/)
      end

      def whitespace_at?(index)
        index < @text.length && @text[index].match?(/\s/)
      end

      def parenthesis?(char)
        ["(", ")"].include?(char)
      end

      def quote_character?(char)
        ['"', "'"].include?(char)
      end

      def quoted_end(opening_index)
        quote = @text[opening_index]
        index = opening_index + 1
        escaped = false
        while index < @text.length
          char = @text[index]
          return index if char == quote && !escaped

          char == "\\" && !escaped
          escaped = false unless char == "\\"
          index += 1
        end
        @text.length - 1
      end
    end
  end
end
