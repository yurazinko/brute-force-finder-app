# frozen_string_literal: true

module Results
  # Keeps fallback-derived matches visibly unverified, applies a 25-point
  # penalty, and prevents unverified content from entering the normal inbox.
  class UnverifiedPageScorer
    PENALTY = 25
    STRICT_SCORE_CEILING = RelevanceRanker::MAX_SCORE_WITHOUT_CAPTCHA - 1
    BALANCED_SCORE_CEILING = 0

    def self.call(result, text:, keyword_groups:, strict_mode:)
      new(result, text: text, keyword_groups: keyword_groups, strict_mode: strict_mode).call
    end

    def initialize(result, text:, keyword_groups:, strict_mode:)
      @result = result
      @text = text.to_s
      @keyword_groups = Array(keyword_groups)
      @strict_mode = strict_mode
    end

    def call
      attributes = {
        verification_status: "unverified_error",
        relevance_score: capped_score(penalized_existing_score)
      }
      return attributes if @text.blank? || @keyword_groups.empty?

      rank = RelevanceRanker.call(
        @result,
        @text,
        @keyword_groups,
        @result.url,
        strict_mode: @strict_mode
      )
      return attributes unless rank.verification_status == "verified"

      attributes.merge(
        relevance_score: capped_score(rank.relevance_score.to_i - PENALTY),
        matched_keywords: (Array(@result.matched_keywords) + Array(rank.matched_keywords)).uniq
      )
    end

    private

    def penalized_existing_score
      score = @result.relevance_score.to_i
      already_unverified = @result.respond_to?(:verification_status) &&
                           @result.verification_status == "unverified_error"

      already_unverified ? score : score - PENALTY
    end

    def capped_score(score)
      ceiling = @strict_mode ? STRICT_SCORE_CEILING : BALANCED_SCORE_CEILING
      [score, ceiling].min
    end
  end
end
