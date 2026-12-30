# frozen_string_literal: true

module QuickSearch
  class Store
    class ResultsRepository
      class << self
        def append(token, records)
          return if records.blank? || !Support.valid_token?(token)

          serialized = records.map { |record| record.stringify_keys.slice(*RESULT_FIELDS).to_json }
          Sidekiq.redis do |redis|
            Support.eval_script(
              redis,
              Scripts::APPEND_RESULTS,
              keys: [Keys.data(token), Keys.results(token)],
              argv: [TTL, *serialized]
            )
          end
        end

        def all(token, user_id: :any)
          return [] unless StateRepository.fetch(token, user_id: user_id)

          entries = Sidekiq.redis { |redis| redis.lrange(Keys.results(token), 0, -1) }
          entries.filter_map { |entry| Support.parse_json_or_nil(entry) }
        end

        def find(token, url_hash:, user_id: :any)
          all(token, user_id: user_id).find { |record| record["url_hash"] == url_hash }
        end

        def update!(token, url_hash:, attributes:)
          return unless Support.valid_token?(token)

          Sidekiq.redis do |redis|
            entries = redis.lrange(Keys.results(token), 0, -1)
            index = find_result_index(entries, url_hash)
            next unless index

            replace_result_at(redis, token, entries[index], index, attributes)
          end
        rescue JSON::ParserError
          nil
        end

        private

        def find_result_index(entries, url_hash)
          entries.index do |entry|
            Support.parse_json_or_nil(entry)&.dig("url_hash") == url_hash
          end
        end

        def replace_result_at(redis, token, raw_entry, index, attributes)
          updated_record = JSON.parse(raw_entry).merge(attributes.stringify_keys)
          redis.lset(Keys.results(token), index, JSON.generate(updated_record))
          redis.expire(Keys.results(token), TTL)
          updated_record
        end
      end
    end
  end
end
