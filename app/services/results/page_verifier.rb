# frozen_string_literal: true

module Results
  # Shared page-fetch and verdict logic for persisted campaign results and
  # transient Quick Search results. Queueing, retry counters and persistence
  # remain the responsibility of each job.
  class PageVerifier
    Outcome = Struct.new(:attributes, :fetch_result, :retryable, keyword_init: true)

    def self.call(result, search:)
      new(result, search: search).call
    end

    def initialize(result, search:)
      @result = result
      @search = search
      @parsed_query = DorkParser.parse(search.query_conditions)
    end

    def call
      return excluded_site_outcome if excluded_site?

      fetch_result = fetch_page
      return retry_outcome(fetch_result) if transient_failure?(fetch_result)

      Outcome.new(attributes: attributes_for(fetch_result), fetch_result: fetch_result, retryable: false)
    end

    private

    def excluded_site?
      ExcludedSiteMatcher.matches?(@result.url, @parsed_query.excluded_sites)
    end

    def excluded_site_outcome
      Outcome.new(
        attributes: { verification_status: "mismatch", relevance_score: 0, matched_keywords: [] },
        retryable: false
      )
    end

    def fetch_page
      StreamingPageFetcher.fetch_and_match(@result.url, keyword_groups: @parsed_query.groups)
    end

    def retry_outcome(fetch_result)
      Outcome.new(fetch_result: fetch_result, retryable: true)
    end

    def transient_failure?(fetch_result)
      %i[error captcha].include?(fetch_result.status) && !permanent_failure?(fetch_result)
    end

    def permanent_failure?(fetch_result)
      fetch_result.try(:permanent?) == true
    end

    def attributes_for(fetch_result)
      case fetch_result.status
      when :verified then verified_or_mismatch_attributes(fetch_result)
      when :degraded, :extraction_failed then unverified_attributes(fetch_result)
      when :unsupported_content_type then unsupported_content_attributes
      else failed_attributes
      end
    end

    def verified_or_mismatch_attributes(fetch_result)
      rank = rank_page(fetch_result)
      return operator_only_attributes if operator_only_pending?(rank)

      rank_attributes(rank)
    end

    def rank_page(fetch_result)
      RelevanceRanker.call(
        @result,
        fetch_result.text,
        @parsed_query.groups,
        @result.url,
        strict_mode: @search.strict_mode?,
        excluded_terms: @parsed_query.excluded_terms
      )
    end

    def operator_only_pending?(rank)
      @parsed_query.groups.empty? && rank.verification_status == "pending"
    end

    def operator_only_attributes
      {
        verification_status: "verified",
        relevance_score: RelevanceRanker::MAX_SCORE,
        matched_keywords: []
      }
    end

    def rank_attributes(rank)
      status = rank.verification_status == "verified" ? "verified" : "mismatch"
      {
        verification_status: status,
        relevance_score: rank.relevance_score.to_i.clamp(0, RelevanceRanker::MAX_SCORE),
        matched_keywords: Array(rank.matched_keywords).uniq
      }
    end

    def unverified_attributes(fetch_result)
      UnverifiedPageScorer.call(
        @result,
        text: fetch_result.text,
        keyword_groups: @parsed_query.groups,
        strict_mode: @search.strict_mode?,
        excluded_terms: @parsed_query.excluded_terms
      )
    end

    def unsupported_content_attributes
      { verification_status: "unverified_degraded", relevance_score: 0, matched_keywords: [] }
    end

    def failed_attributes
      { verification_status: "unverified_error", relevance_score: 0, matched_keywords: [] }
    end
  end
end
