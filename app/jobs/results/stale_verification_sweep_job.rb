# frozen_string_literal: true

module Results
  # Recovers verification work that was lost or is due for a scheduled retry.
  #
  # A row is picked up when
  #   * its lease/retry time (next_verification_at) has passed, or
  #   * it is `pending`, was never claimed, and has not been touched for STALE_AFTER.
  # `unverified_*` rows with next_verification_at = NULL are terminal and ignored.
  # Every picked row is leased before it is enqueued, so consecutive sweeps cannot
  # enqueue it twice, and one run never starves rows behind a block of dead URLs.
  class StaleVerificationSweepJob < ApplicationJob
    sidekiq_options queue: :verifications, retry: 3

    STALE_AFTER = 30.minutes
    BATCH_SIZE = 200
    STATUSES = %w[pending unverified_error unverified_captcha unverified_degraded].freeze

    def perform(user_id)
      claim_due_result_ids(user_id).each do |result_id|
        Results::VerificationJob.perform_async(result_id, user_id)
      end
    end

    private

    def claim_due_result_ids(user_id)
      now = Time.current

      Result.transaction do
        ids = due_scope(user_id, now)
              .order(Arel.sql("COALESCE(results.next_verification_at, results.updated_at)"))
              .limit(BATCH_SIZE)
              .lock("FOR UPDATE SKIP LOCKED")
              .pluck(:id)
        Result.where(id: ids).update_all(next_verification_at: now + Results::VerificationJob::CLAIM_LEASE) if ids.any?
        ids
      end
    end

    def due_scope(user_id, now)
      Result.where(user_id: user_id, verification_status: STATUSES).where(
        "results.next_verification_at <= :now OR " \
        "(results.verification_status = 'pending' AND results.next_verification_at IS NULL " \
        "AND results.updated_at < :stale)",
        now: now, stale: now - STALE_AFTER
      )
    end
  end
end
