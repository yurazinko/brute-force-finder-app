# frozen_string_literal: true

module QuickSearch
  class Store
    module Support
      module_function

      # RedisClient expects the EVAL command as a flattened argument list.
      def eval_script(redis, script, keys:, argv:)
        redis.call("EVAL", script, keys.size.to_s, *keys, *argv.map(&:to_s))
      end

      def parse_json_or_nil(raw)
        return nil if raw.blank?

        JSON.parse(raw)
      rescue JSON::ParserError
        nil
      end

      def valid_token?(token)
        token.to_s.match?(/\A[a-f0-9]{32}\z/)
      end

      def validate_token!(token)
        raise ArgumentError, "Invalid quick search token" unless valid_token?(token)
      end
    end
  end
end
