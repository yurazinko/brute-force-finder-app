# frozen_string_literal: true

module Results
  class VerificationJob < ApplicationJob
    sidekiq_options queue: :verifications, retry: 3

    sidekiq_retry_in { |count, _| [30.seconds, 2.minutes, 10.minutes][count] || 30.minutes }

    def self.enqueue_after_commit(result_ids, user_id)
      ids = Array(result_ids).filter_map(&:presence)
      ids.uniq!
      return if ids.empty? || user_id.blank?

      ActiveRecord.after_all_transactions_commit do
        ids.each { |result_id| perform_async(result_id, user_id) }
      end
    end

    def perform(result_id, _user_id = nil)
      result = Result.find_by(id: result_id)
      return if result.nil? || result.verification_status == "verified"
      return if throttled?(result)

      keyword_groups = Results::DorkParser.parse_groups(result.search.query_conditions)
      fetch_res = Results::StreamingPageFetcher.fetch_and_match(result.url, keyword_groups: keyword_groups)

      case fetch_res.status
      when :verified
        apply_successful_verification(result, fetch_res, keyword_groups)
      when :degraded, :extraction_failed
        apply_unverified_page_result(result, fetch_res, keyword_groups)
      else
        apply_failed_verification(result, fetch_res, keyword_groups)
      end

      SearchCampaigns::LifecycleNotifier.broadcast_result_update(result)
    end

    private

    def throttled?(result)
      domain = extract_domain(result.url)
      return false unless domain

      cache_key = "domain_throttle:#{domain}"

      acquired = Rails.cache.write(cache_key, true, nx: true, expires_in: 3.seconds)

      unless acquired
        self.class.perform_in(rand(3..6).seconds, result.id)
        return true
      end

      false
    end

    def extract_domain(url)
      URI.parse(url).host
    rescue StandardError
      nil
    end

    def apply_successful_verification(result, fetch_res, keyword_groups)
      rank_result = rank_page_content(result, fetch_res, keyword_groups)
      if rank_result.verification_status == "verified"
        persist_verified_rank(result, rank_result)
      else
        apply_unverified_page_result(result, fetch_res, keyword_groups, rank_result: rank_result)
      end
    end

    def rank_page_content(result, fetch_res, keyword_groups)
      Results::RelevanceRanker.call(
        result,
        fetch_res.text,
        keyword_groups,
        result.url,
        strict_mode: result.search.strict_mode?
      )
    end

    def persist_verified_rank(result, rank_result)
      result.update!(
        matched_keywords: Array(rank_result.matched_keywords).uniq,
        relevance_score: rank_result.relevance_score,
        verification_status: "verified"
      )
    end

    def apply_unverified_page_result(result, fetch_res, keyword_groups, rank_result: nil)
      attributes = Results::UnverifiedPageScorer.call(
        result,
        text: fetch_res.text,
        keyword_groups: keyword_groups,
        strict_mode: result.search.strict_mode?,
        rank_result: rank_result
      )
      result.update!(attributes)
    end

    def apply_failed_verification(result, fetch_res, keyword_groups)
      strict_mode = result.search.strict_mode?
      attributes = Results::UnverifiedPageScorer.call(
        result,
        text: "",
        keyword_groups: keyword_groups,
        strict_mode: strict_mode
      )
      attributes[:verification_status] = failed_verification_status(fetch_res)
      apply_captcha_score_floor(attributes, result, keyword_groups, strict_mode) if fetch_res.captcha_detected?
      result.update!(attributes)
    end

    def failed_verification_status(fetch_res)
      fetch_res.captcha_detected? ? "unverified_captcha" : "unverified_error"
    end

    def apply_captcha_score_floor(attributes, result, keyword_groups, strict_mode)
      return unless Results::RelevanceRanker.captcha_candidate?(
        result.matched_keywords,
        keyword_groups,
        strict_mode: strict_mode
      )

      score = attributes[:relevance_score].to_i
      floor = Results::RelevanceRanker::CAPTCHA_SCORE_FLOOR
      attributes[:relevance_score] = [score, floor].max
    end
  end
end
