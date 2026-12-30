# frozen_string_literal: true

require "json"

module QuickSearch
  class Store
    TTL = 1.hour.to_i
    MAX_QUERY_LENGTH = 500
    RESULT_FIELDS = %w[
      url url_hash title content engine status acknowledged relevance_score
      matched_keywords verification_status created_at
    ].freeze

    class << self
      def create!(...) = StateRepository.create!(...)

      def fetch(...) = StateRepository.fetch(...)

      def update!(...) = StateRepository.update!(...)

      def append_results(...) = ResultsRepository.append(...)

      def clear!(token)
        return false unless Support.valid_token?(token)

        hashes = results(token).filter_map { |record| record["url_hash"] }
        updated = update!(
          token,
          status: "cleared",
          active_engine: nil,
          message: "Quick Search results cleared.",
          results_count: 0,
          verification_pending_count: 0
        )
        keys = [Keys.results(token), *hashes.map { |url_hash| Keys.verification_done(token, url_hash) }]
        Sidekiq.redis { |redis| redis.del(*keys) }
        updated.present?
      end

      def results(...) = ResultsRepository.all(...)

      def result(...) = ResultsRepository.find(...)

      def update_result!(...) = ResultsRepository.update!(...)

      def begin_verifications!(token, total)
        update!(
          token,
          status: "verifying",
          active_engine: "Verification",
          message: "Verifying #{total} results…",
          engines_finished: true,
          verification_total_count: total,
          verification_completed_count: 0,
          verification_pending_count: total
        )
      end

      def complete_verification!(...) = StateRepository.complete_verification!(...)
    end
  end
end
