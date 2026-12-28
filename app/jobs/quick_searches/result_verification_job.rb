# frozen_string_literal: true

module QuickSearches
  class ResultVerificationJob < ApplicationJob
    sidekiq_options queue: :verifications, retry: 0

    def self.rls_tenant_optional? = true

    MAX_FETCH_ATTEMPTS = Results::VerificationJob::MAX_FETCH_ATTEMPTS
    RETRY_DELAYS = Results::VerificationJob::RETRY_DELAYS

    def perform(token, user_id, url_hash, attempt = 0)
      initialize_verification(token, user_id, url_hash)
      verify_pending_result(attempt) if pending_verification_needed?
    rescue StandardError => e
      handle_verification_error(e)
    ensure
      finalize_verification unless @rescheduled
    end

    private

    attr_reader :token, :user_id, :url_hash, :search

    def initialize_verification(token, user_id, url_hash)
      @token = token
      @user_id = user_id
      @url_hash = url_hash
      @rescheduled = false
    end

    def verify_pending_result(attempt)
      @search = build_transient_search
      result = build_result(load_attributes)
      return if throttled?(result, attempt)

      publish_progress
      persist_outcome(Results::PageVerifier.call(result, search: search), result, attempt)
    end

    def persist_outcome(outcome, result, attempt)
      if outcome.retryable && attempt < MAX_FETCH_ATTEMPTS
        schedule_retry(attempt, outcome.fetch_result)
        return
      end

      attributes = outcome.attributes || terminal_failure_attributes(result, outcome.fetch_result)
      persist_and_broadcast(attributes)
    end

    def pending_verification_needed?
      @quick_search = QuickSearch::Store.fetch(token, user_id: user_id)
      return false unless @quick_search

      attributes = load_attributes
      attributes.present? && attributes["verification_status"] == "pending"
    end

    def load_attributes = QuickSearch::Store.result(token, url_hash: url_hash, user_id: user_id)

    def build_transient_search
      query = @quick_search.fetch("query")

      Search.new(
        user: User.find_by(id: user_id),
        title: query.truncate(80),
        query_conditions: QuickSearch::QueryFormatter.call(query),
        relevance_mode: Search::DEFAULT_RELEVANCE_MODE
      )
    end

    def build_result(attributes) = Result.new(attributes).tap { |record| record.search = search }

    def throttled?(result, attempt)
      domain = Addressable::URI.parse(result.url).host
      return false if domain.blank?
      return false if Results::DomainThrottle.acquire?(domain)

      self.class.perform_in(rand(3..6).seconds, token, user_id, url_hash, attempt)
      @rescheduled = true
      true
    rescue Addressable::URI::InvalidURIError
      false
    end

    def schedule_retry(attempt, fetch_result)
      default_delay = RETRY_DELAYS.fetch(attempt, RETRY_DELAYS.last)
      server_delay = (fetch_result&.retry_after || 0).to_i.seconds
      self.class.perform_in([default_delay, server_delay].max, token, user_id, url_hash, attempt + 1)
      @rescheduled = true
    end

    def publish_progress
      total = @quick_search.fetch("verification_total_count", 0).to_i
      completed = @quick_search.fetch("verification_completed_count", 0).to_i
      state = QuickSearch::Store.update!(
        token,
        status: "verifying",
        active_engine: "Verification",
        message: "Verifying results (#{[completed + 1, total].min}/#{total})…"
      )
      QuickSearch::Broadcaster.status(token, state) if state
    end

    def terminal_failure_attributes(result, fetch_result)
      status = fetch_result&.status == :captcha ? "unverified_captcha" : "unverified_error"
      parsed = Results::DorkParser.parse(search.query_conditions)
      score = if status == "unverified_captcha" && Results::RelevanceRanker.captcha_candidate?(
        result.matched_keywords,
        parsed.groups,
        strict_mode: search.strict_mode?
      )
                Results::RelevanceRanker::CAPTCHA_SCORE_FLOOR
              else
                0
              end
      { verification_status: status, relevance_score: score, matched_keywords: [] }
    end

    def persist_and_broadcast(attributes)
      updated = QuickSearch::Store.update_result!(token, url_hash: url_hash, attributes: attributes)
      return unless updated && search

      QuickSearch::Broadcaster.replace_result(token, build_result(updated))
    end

    def handle_verification_error(error)
      Rails.logger.warn(
        "[QuickSearches::ResultVerificationJob] Verification failed for #{url_hash}: " \
        "#{error.class}: #{error.message}"
      )
      persist_and_broadcast(verification_error_attributes)
    end

    def verification_error_attributes
      { verification_status: "unverified_error", relevance_score: 0, matched_keywords: [] }
    end

    def finalize_verification
      return unless token.present? && url_hash.present?

      state = QuickSearch::Store.complete_verification!(token, url_hash: url_hash)
      QuickSearch::Broadcaster.status(token, state) if state
    end
  end
end
