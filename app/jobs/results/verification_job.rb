# frozen_string_literal: true

module Results
  class VerificationJob < ApplicationJob
    sidekiq_options queue: :verifications, retry: 0

    # Retry transient fetch failures (network, throttling, access denial, 5xx, explicit challenges).
    MAX_FETCH_ATTEMPTS = 3
    RETRY_DELAYS = [30.seconds, 2.minutes, 10.minutes].freeze

    # Retry budget across sweep runs. When a whole in-job chain ends in a transient
    # failure the result is retried again after these gaps, then left alone.
    SWEEP_BACKOFFS = [1.hour, 6.hours, 24.hours].freeze

    # While a job is queued or running, the sweep must not enqueue the same result again.
    CLAIM_LEASE = 45.minutes

    def self.enqueue_after_commit(result_ids, user_id)
      ids = Array(result_ids).filter_map(&:presence)
      ids.uniq!
      return if ids.empty? || user_id.blank?

      ActiveRecord.after_all_transactions_commit do
        claim_lease(ids)
        ids.each { |result_id| perform_async(result_id, user_id) }
      end
    end

    def self.claim_lease(ids)
      Result.where(id: ids).update_all(next_verification_at: Time.current + CLAIM_LEASE)
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.warn("[Results::VerificationJob] Could not claim lease: #{e.class}: #{e.message}")
    end

    # slot_held = 1 means this run was scheduled at a slot already reserved for it.
    def perform(result_id, user_id = nil, attempt = 0, slot_held = 0)
      result = Result.find_by(id: result_id)
      return if result.nil? || result.verification_status.in?(%w[verified mismatch])
      return if deferred_to_domain_slot?(result, user_id, attempt, slot_held)

      result.update_columns(next_verification_at: Time.current + CLAIM_LEASE)
      outcome = Results::PageVerifier.call(result, search: result.search)
      if outcome.retryable && attempt < MAX_FETCH_ATTEMPTS
        schedule_retry(result.id, user_id, attempt, outcome.fetch_result)
        return
      end

      result.update!(final_attributes(result, outcome))
      SearchCampaigns::LifecycleNotifier.broadcast_result_update(result)
    end

    private

    # Instead of polling the throttle every few seconds, reserve the domain's next free
    # slot once and schedule this job exactly there. The lease is extended to cover the
    # wait so the sweep does not enqueue a duplicate in the meantime.
    def deferred_to_domain_slot?(result, user_id, attempt, slot_held)
      return false if slot_held.to_i.positive?

      domain = Addressable::URI.parse(result.url).host
      return false if domain.blank?

      delay = Results::DomainThrottle.reserve(domain)
      return false unless delay.positive?

      result.update_columns(next_verification_at: Time.current + delay + CLAIM_LEASE)
      self.class.perform_in(delay, result.id, user_id, attempt, 1)
      true
    rescue Addressable::URI::InvalidURIError
      false
    end

    def schedule_retry(result_id, user_id, attempt, fetch_result)
      delay = retry_delay(attempt, fetch_result)
      self.class.perform_in(delay, result_id, user_id, attempt + 1)
    end

    def retry_delay(attempt, fetch_result)
      default_delay = RETRY_DELAYS.fetch(attempt, RETRY_DELAYS.last)
      server_delay = (fetch_result&.retry_after || 0).to_i.seconds
      [default_delay, server_delay].max
    end

    def final_attributes(result, outcome)
      attributes = outcome.attributes || terminal_failure_attributes(result, outcome.fetch_result)
      attributes.merge(schedule_attributes(result, outcome))
    end

    # A definitive verdict (verified, mismatch, degraded, unsupported, permanent HTTP
    # error) is never retried. Only a transient failure that exhausted the in-job chain
    # is rescheduled, with growing gaps and a hard budget.
    def schedule_attributes(result, outcome)
      return { next_verification_at: nil } unless outcome.retryable

      attempts = result.verification_attempts + 1
      backoff = SWEEP_BACKOFFS[attempts - 1]
      server_delay = (outcome.fetch_result&.retry_after || 0).to_i.seconds
      backoff = [backoff, server_delay].max if backoff
      { verification_attempts: attempts, next_verification_at: backoff && (Time.current + backoff) }
    end

    def terminal_failure_attributes(result, fetch_result)
      status = fetch_result&.status == :captcha ? "unverified_captcha" : "unverified_error"
      score = if status == "unverified_captcha" && captcha_candidate?(result)
                RelevanceRanker::CAPTCHA_SCORE_FLOOR
              else
                0
              end

      { verification_status: status, relevance_score: score, matched_keywords: [] }
    end

    def captcha_candidate?(result)
      parsed = DorkParser.parse(result.search.query_conditions)
      RelevanceRanker.captcha_candidate?(
        result.matched_keywords,
        parsed.groups,
        strict_mode: result.search.strict_mode?
      )
    end
  end
end
