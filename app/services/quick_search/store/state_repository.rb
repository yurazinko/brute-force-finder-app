# frozen_string_literal: true

module QuickSearch
  class Store
    class StateRepository
      class << self
        def create!(token:, user_id:, query:)
          Support.validate_token!(token)
          payload = initial_payload(token: token, user_id: user_id, query: query)

          Sidekiq.redis do |redis|
            redis.multi do |transaction|
              transaction.set(Keys.data(token), JSON.generate(payload), ex: TTL)
              transaction.del(Keys.results(token))
            end
          end

          payload
        end

        def fetch(token, user_id: :any)
          return if token.blank? || !Support.valid_token?(token)

          data = Support.parse_json_or_nil(Sidekiq.redis { |redis| redis.get(Keys.data(token)) })
          return unless data
          return if data["status"] == "cleared"
          return if user_id != :any && data["user_id"].to_s != user_id.to_s

          data
        end

        def update!(token, attributes)
          return unless Support.valid_token?(token)

          serialized = Sidekiq.redis do |redis|
            Support.eval_script(
              redis,
              Scripts::UPDATE,
              keys: [Keys.data(token)],
              argv: [JSON.generate(attributes.stringify_keys), TTL]
            )
          end
          Support.parse_json_or_nil(serialized)
        end

        def complete_verification!(token, url_hash:)
          return unless Support.valid_token?(token)

          serialized = Sidekiq.redis do |redis|
            Support.eval_script(
              redis,
              Scripts::COMPLETE_VERIFICATION,
              keys: [Keys.data(token), Keys.verification_done(token, url_hash)],
              argv: [TTL]
            )
          end
          Support.parse_json_or_nil(serialized)
        end

        private

        def initial_payload(token:, user_id:, query:)
          {
            "token" => token, "user_id" => user_id, "query" => query,
            "status" => "queued", "message" => "Preparing your search…",
            "active_engine" => nil, "results_count" => 0, "failed_engines" => [],
            "engines_finished" => false, "verification_total_count" => 0,
            "verification_completed_count" => 0, "verification_pending_count" => 0
          }
        end
      end
    end
  end
end
