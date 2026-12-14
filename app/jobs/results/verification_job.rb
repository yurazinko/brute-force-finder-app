# frozen_string_literal: true

module Results
  class VerificationJob < ApplicationJob
    sidekiq_options queue: :verifications, retry: 0

    MAX_FETCH_ATTEMPTS = 3
    RETRY_DELAYS = [30.seconds, 2.minutes, 10.minutes].freeze

    def self.enqueue_after_commit(result_ids, user_id)
      ids = Array(result_ids).filter_map(&:presence)
      ids.uniq!
      return if ids.empty? || user_id.blank?

      ActiveRecord.after_all_transactions_commit do
        ids.each { |result_id| perform_async(result_id, user_id) }
      end
    end

    def perform(result_id, user_id = nil, attempt = 0)
      result = Result.find_by(id: result_id)
      return if result.nil? || result.verification_status.in?(%w[verified mismatch])
      return if throttled?(result, user_id, attempt)

      outcome = Results::PageVerifier.call(result, search: result.search)
      if outcome.retryable && attempt < MAX_FETCH_ATTEMPTS
        schedule_retry(result.id, user_id, attempt)
        return
      end

      attributes = outcome.attributes || terminal_failure_attributes(result, outcome.fetch_result)
      result.update!(attributes)
      SearchCampaigns::LifecycleNotifier.broadcast_result_update(result)
    end

    private

    def throttled?(result, user_id, attempt)
      domain = Addressable::URI.parse(result.url).host
      return false if domain.blank?
      return false if Results::DomainThrottle.acquire?(domain)

      self.class.perform_in(rand(3..6).seconds, result.id, user_id, attempt)
      true
    rescue Addressable::URI::InvalidURIError
      false
    end

    def schedule_retry(result_id, user_id, attempt)
      delay = RETRY_DELAYS.fetch(attempt, RETRY_DELAYS.last)
      self.class.perform_in(delay, result_id, user_id, attempt + 1)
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
