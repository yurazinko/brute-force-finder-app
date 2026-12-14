# frozen_string_literal: true

module Results
  # Scores content recovered from a degraded extraction. Definitive content
  # mismatches use `mismatch`; incomplete extraction uses `unverified_degraded`.
  class UnverifiedPageScorer
    PENALTY = 25
    STRICT_SCORE_CEILING = RelevanceRanker::MAX_SCORE_WITHOUT_CAPTCHA - 1
    BALANCED_SCORE_CEILING = 0

    def self.call(result, **)
      new(result, **).call
    end

    def initialize(result, **options)
      @result = result
      @text = options.fetch(:text).to_s
      @keyword_groups = Array(options[:keyword_groups])
      @strict_mode = options[:strict_mode]
      @rank_result = options[:rank_result]
      @excluded_terms = Array(options[:excluded_terms])
    end

    def call
      rank = rank_result
      excluded_match = @excluded_terms.any? { |term| KeywordMatcher.include?(@text, term) }

      # A complete extraction failure provides no page-level evidence. Keep it
      # distinct from a network error, but do not carry provisional title/URL
      # relevance into the final score.
      return empty_extraction_attributes if @text.blank?

      if excluded_match || rank.verification_status == "mismatch"
        return {
          verification_status: "mismatch",
          relevance_score: excluded_match ? 0 : rank.relevance_score.to_i.clamp(0, RelevanceRanker::MAX_SCORE),
          matched_keywords: excluded_match ? [] : Array(rank.matched_keywords).uniq
        }
      end

      degraded_attributes(rank)
    end

    private

    def empty_extraction_attributes
      {
        verification_status: "unverified_degraded",
        relevance_score: 0,
        matched_keywords: []
      }
    end

    def degraded_attributes(rank)
      {
        verification_status: "unverified_degraded",
        relevance_score: capped_score([rank.relevance_score.to_i - PENALTY, 0].max),
        matched_keywords: Array(rank.matched_keywords).uniq
      }
    end

    def rank_result
      @rank_result || RelevanceRanker.call(
        @result,
        @text,
        @keyword_groups,
        @result.url,
        strict_mode: @strict_mode,
        excluded_terms: @excluded_terms
      )
    end

    def capped_score(score)
      return BALANCED_SCORE_CEILING unless @strict_mode

      score.clamp(0, STRICT_SCORE_CEILING)
    end
  end
end
