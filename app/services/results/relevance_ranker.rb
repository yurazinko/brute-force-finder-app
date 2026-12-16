# frozen_string_literal: true

module Results
  class RelevanceRanker
    RankResult = Struct.new(
      :relevance_score,
      :matched_keywords,
      :verification_status,
      :valid?,
      :primary_group_missing,
      keyword_init: true
    )

    MAX_SCORE = 100
    FIRST_GROUP_PENALTY = 150
    CAPTCHA_SCORE_FLOOR = 25
    MAX_SCORE_WITHOUT_CAPTCHA = MAX_SCORE - CAPTCHA_SCORE_FLOOR

    def self.call(result, text, keyword_groups, url, **)
      new(result, text, keyword_groups, url, **).call
    end

    def self.matched_group_flags(matched_keywords, keyword_groups)
      normalized_matches = Array(matched_keywords).map { |keyword| KeywordMatcher.normalize(keyword) }
      Array(keyword_groups).map do |group|
        Array(group).any? { |keyword| normalized_matches.include?(KeywordMatcher.normalize(keyword)) }
      end
    end

    def self.first_group_matched?(matched_keywords, keyword_groups)
      matched_group_flags(matched_keywords, keyword_groups).first == true
    end

    def self.captcha_candidate?(matched_keywords, keyword_groups, strict_mode:)
      groups = Array(keyword_groups)
      flags = matched_group_flags(matched_keywords, groups)
      return false unless flags.first

      strict_mode || groups.one? || flags.drop(1).any?
    end

    def initialize(result, text, keyword_groups, url, **options)
      @result = result
      @text = text.to_s
      @keyword_groups = parse_keyword_groups(keyword_groups)
      @excluded_terms = Array(options[:excluded_terms]).dup
      @excluded_terms.map!(&:to_s)
      @excluded_terms.reject!(&:blank?)
      @url = url
      @explicit_strict_mode = options[:strict_mode]
    end

    def call
      evaluation = evaluate_text(@text)
      status = verification_status_for(evaluation)

      build_rank(evaluation, status)
    end

    private

    def parse_keyword_groups(keyword_groups)
      groups = Array(keyword_groups).map do |group|
        terms = Array(group).compact
        terms.map!(&:to_s)
        terms.reject!(&:blank?)
        terms
      end
      groups.reject!(&:empty?)
      groups
    end

    def evaluate_text(text)
      group_matches = @keyword_groups.map { |group| KeywordMatcher.first_match(text, group) }
      group_flags = group_matches.map(&:present?)
      excluded_matches = @excluded_terms.select { |term| KeywordMatcher.include?(text, term) }

      {
        matched_keywords: group_matches.compact,
        group_flags: group_flags,
        matched_groups_count: group_flags.count(true),
        first_group_matched: group_flags.first == true,
        subsequent_group_matched: group_flags.drop(1).any?,
        all_matched: group_flags.all? && group_flags.any?,
        excluded_matches: excluded_matches
      }
    end

    def verification_status_for(evaluation)
      return "mismatch" if evaluation[:excluded_matches].any?
      return "pending" if @keyword_groups.empty?

      required_groups_matched?(evaluation) ? "verified" : "mismatch"
    end

    def required_groups_matched?(evaluation)
      flags = evaluation[:group_flags]
      return false if flags.empty?
      return flags.all? if strict_mode?

      evaluation[:first_group_matched] &&
        (@keyword_groups.one? || evaluation[:subsequent_group_matched])
    end

    def build_rank(evaluation, status)
      RankResult.new(
        relevance_score: calculate_score(evaluation),
        matched_keywords: evaluation[:excluded_matches].any? ? [] : evaluation[:matched_keywords],
        verification_status: status,
        valid?: evaluate_validity(evaluation),
        primary_group_missing: @keyword_groups.any? && !evaluation[:first_group_matched]
      )
    end

    def calculate_score(evaluation)
      return 0 if no_positive_score?(evaluation)

      score = matched_group_score(evaluation)
      score = apply_primary_group_penalty(score, evaluation)
      apply_balanced_mode_floor(score, evaluation).clamp(0, MAX_SCORE)
    end

    def no_positive_score?(evaluation)
      @keyword_groups.empty? || evaluation[:excluded_matches].any?
    end

    def matched_group_score(evaluation)
      matched_ratio = evaluation[:matched_groups_count].fdiv(@keyword_groups.size)
      (matched_ratio * MAX_SCORE).round
    end

    def apply_primary_group_penalty(score, evaluation)
      evaluation[:first_group_matched] ? score : score - FIRST_GROUP_PENALTY
    end

    def apply_balanced_mode_floor(score, evaluation)
      return score if strict_mode? || @keyword_groups.one?
      return score if evaluation[:first_group_matched] && evaluation[:subsequent_group_matched]

      0
    end

    def strict_mode?
      return @explicit_strict_mode unless @explicit_strict_mode.nil?

      @result.respond_to?(:search) && @result.search.respond_to?(:strict_mode?) && @result.search.strict_mode?
    end

    def evaluate_validity(evaluation)
      return false if evaluation[:excluded_matches].any?
      return true if @keyword_groups.empty?

      evaluation[:matched_groups_count].positive?
    end
  end
end
