# frozen_string_literal: true

module Results
  # Keeps fallback-derived matches visibly unverified, applies a 25-point
  # penalty, and prevents unverified content from entering the normal inbox.
  class UnverifiedPageScorer
    PENALTY = 25
    STRICT_SCORE_CEILING = RelevanceRanker::MAX_SCORE_WITHOUT_CAPTCHA - 1
    BALANCED_SCORE_CEILING = 0

    def self.call(result, text:, keyword_groups:, strict_mode:, rank_result: nil)
      new(
        result,
        text: text,
        keyword_groups: keyword_groups,
        strict_mode: strict_mode,
        rank_result: rank_result
      ).call
    end

    def initialize(result, text:, keyword_groups:, strict_mode:, rank_result: nil)
      @result = result
      @text = text.to_s
      @keyword_groups = Array(keyword_groups)
      @strict_mode = strict_mode
      @rank_result = rank_result
    end

    def call
      attributes = base_attributes
      return attributes unless rankable_content?

      apply_rank(attributes, rank_result)
    end

    private

    def base_attributes
      {
        verification_status: "unverified_error",
        relevance_score: capped_score(penalized_existing_score),
        matched_keywords: []
      }
    end

    def rankable_content?
      @text.present? && !@keyword_groups.empty?
    end

    def rank_result
      @rank_result || RelevanceRanker.call(
        @result,
        @text,
        @keyword_groups,
        @result.url,
        strict_mode: @strict_mode
      )
    end

    def apply_rank(attributes, rank)
      attributes[:matched_keywords] = Array(rank.matched_keywords).uniq
      return attributes unless rank.verification_status == "verified"

      attributes.merge(relevance_score: capped_score(rank.relevance_score.to_i - PENALTY))
    end

    def penalized_existing_score
      score = @result.relevance_score.to_i
      already_unverified = @result.respond_to?(:verification_status) &&
                           @result.verification_status.to_s.start_with?("unverified")

      already_unverified ? score : score - PENALTY
    end

    def capped_score(score)
      # Balanced mode admits results only when a later keyword group is present.
      # Unverified/degraded content cannot satisfy that admission rule, so it
      # must remain exactly at zero rather than becoming negative after penalty.
      return BALANCED_SCORE_CEILING unless @strict_mode

      [score, STRICT_SCORE_CEILING].min
    end
  end
end
