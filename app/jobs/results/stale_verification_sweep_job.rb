# frozen_string_literal: true

module Results
  class StaleVerificationSweepJob < ApplicationJob
    sidekiq_options queue: :verifications, retry: 3

    STALE_AFTER = 30.minutes
    BATCH_SIZE = 500
    STATUSES = %w[pending unverified_error unverified_captcha unverified_degraded].freeze

    def perform(user_id)
      Result.where(user_id: user_id, verification_status: STATUSES)
            .where(results: { updated_at: ...STALE_AFTER.ago })
            .order(:updated_at)
            .limit(BATCH_SIZE)
            .pluck(:id)
            .each { |result_id| Results::VerificationJob.perform_async(result_id, user_id) }
    end
  end
end
