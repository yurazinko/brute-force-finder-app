# frozen_string_literal: true

module Results
  # Search-engine preview text is noisy and may only be used as a cheap hint
  # that a page is worth fetching. It never contributes to a verdict or score.
  class PreviewCandidateDetector
    MAX_PREVIEW_CHARACTERS = 20_000

    def self.call(preview, keyword_groups, excluded_terms: [])
      new(preview, keyword_groups, excluded_terms: excluded_terms).call
    end

    def initialize(preview, keyword_groups, excluded_terms: [])
      @preview = preview.to_s[0, MAX_PREVIEW_CHARACTERS].to_s
      @keyword_groups = Array(keyword_groups).map { |group| Array(group) }
      @excluded_terms = Array(excluded_terms)
    end

    def call
      return false if @preview.empty? || @keyword_groups.empty?
      return false if KeywordMatcher.any_match?(@preview, @excluded_terms)

      @keyword_groups.any? { |group| KeywordMatcher.any_match?(@preview, group) }
    end
  end
end
