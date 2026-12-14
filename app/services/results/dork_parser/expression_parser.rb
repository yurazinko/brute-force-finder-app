# frozen_string_literal: true

module Results
  class DorkParser
    class ExpressionParser
      STOP_WORDS = %w[or and not in on at to for of with by is are be].freeze
      BOOLEAN_OPERATORS = %w[AND OR NOT].freeze
      attr_reader :excluded_terms

      def initialize(tokens)
        @tokens = tokens
        @position = 0
        @excluded_terms = []
      end

      def parse
        CnfConverter.call(parse_or_expression)
      end

      private

      def parse_or_expression
        left = parse_and_expression
        while operator?("OR")
          advance
          left = combine(:or, left, parse_and_expression)
        end
        left
      end

      def parse_and_expression
        expressions = []
        until at_end? || operator?("OR") || current_value == ")"
          if operator?("AND")
            advance
          else
            expressions << parse_unary_expression
          end
        end
        expressions.compact.reduce { |left, right| combine(:and, left, right) }
      end

      def parse_unary_expression
        return if at_end?
        return parse_negation if operator?("NOT")
        return parse_negative_term if negative_term?
        return parse_parenthesized_expression if current_value == "("

        parse_term
      end

      def parse_negation
        advance
        collect_excluded_expression
        nil
      end

      def parse_negative_term
        @excluded_terms << current_value.delete_prefix("-")
        advance
        nil
      end

      def parse_parenthesized_expression
        advance
        expression = parse_or_expression
        advance if current_value == ")"
        expression
      end

      def parse_term
        value, = current_token
        advance
        return if stop_word?(value)

        [:term, value]
      end

      def collect_excluded_expression
        return if at_end?
        return collect_excluded_group if current_value == "("
        return collect_following_exclusion if boolean_operator?

        add_excluded_term(current_value, current_token[1])
        advance
      end

      def collect_excluded_group
        advance
        depth = 1
        while !at_end? && depth.positive?
          depth = collect_group_token(depth)
          advance
        end
      end

      def collect_group_token(depth)
        value, quoted = current_token
        return depth + 1 if !quoted && value == "("
        return depth - 1 if !quoted && value == ")"

        add_excluded_term(value, quoted) unless boolean_token?(value, quoted)
        depth
      end

      def collect_following_exclusion
        advance
        collect_excluded_expression
      end

      def add_excluded_term(value, quoted)
        term = value.start_with?("-") && !quoted ? value.delete_prefix("-") : value
        @excluded_terms << term unless stop_word?(term)
      end

      def boolean_token?(value, quoted)
        !quoted && BOOLEAN_OPERATORS.include?(value.upcase)
      end

      def boolean_operator?
        boolean_token?(*current_token)
      end

      def negative_term?
        value, quoted = current_token
        !quoted && value.start_with?("-") && value.length > 1
      end

      def combine(operator, left, right)
        return right unless left
        return left unless right

        [operator, left, right]
      end

      def stop_word?(value)
        normalized = value.to_s.strip.downcase
        !normalized.match?(/\s/) && STOP_WORDS.include?(normalized)
      end

      def current_token = @tokens[@position]
      def current_value = current_token&.first
      def at_end? = @position >= @tokens.length
      def advance = (@position += 1)

      def operator?(name)
        token = current_token
        token && !token[1] && token[0].casecmp(name).zero?
      end
    end
  end
end
