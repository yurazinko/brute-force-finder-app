# frozen_string_literal: true

module Results
  class DorkParser
    class CnfConverter
      MAX_GROUPS = 128
      MAX_ALTERNATIVES_PER_GROUP = 128

      def self.call(expression)
        new.call(expression)
      end

      def call(expression)
        return [] unless expression
        return [[expression[1]]] if expression.first == :term

        left = call(expression[1])
        right = call(expression[2])
        expression.first == :and ? left + right : distribute_or(left, right)
      end

      private

      def distribute_or(left, right)
        return right if left.empty?
        return left if right.empty?

        groups = left.product(right)
        groups.map! { |left_group, right_group| (left_group + right_group).uniq }
        validate_group_limits!(groups)
        groups
      end

      def validate_group_limits!(groups)
        too_many_groups = groups.size > MAX_GROUPS
        too_many_alternatives = groups.any? { |group| group.size > MAX_ALTERNATIVES_PER_GROUP }
        raise ArgumentError, "Query expands to too many keyword groups" if too_many_groups
        raise ArgumentError, "Query expands to too many OR alternatives" if too_many_alternatives
      end
    end
  end
end
