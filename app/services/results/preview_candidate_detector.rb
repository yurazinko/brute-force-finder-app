# frozen_string_literal: true

module Results
  # Search-engine preview text is noisy and must never contribute to a result's
  # relevance score or matched keywords. It can only provide a cheap hint that
  # the real page may be worth fetching and verifying.
  class PreviewCandidateDetector
    MAX_PREVIEW_CHARACTERS = 20_000

    def self.call(preview, keyword_groups)
      new(preview, keyword_groups).call
    end

    def initialize(preview, keyword_groups)
      @preview = preview.to_s[0, MAX_PREVIEW_CHARACTERS].to_s.downcase
      @keyword_groups = Array(keyword_groups).map { |group| Array(group) }
    end

    def call
      return false if @preview.empty? || @keyword_groups.empty?

      # Match the ranker's candidate-retention rule: one query group is enough
      # to justify fetching the page. Unlike the ranker, this result is only a
      # boolean hint; no matched term or score is returned to the caller.
      @keyword_groups.any? do |group|
        group.any? { |keyword| keyword_present?(keyword) }
      end
    end

    private

    def keyword_present?(keyword)
      term = keyword.to_s.downcase.strip
      return false if term.empty?

      if term.match?(/\A[\p{Alnum}_]+\z/u)
        @preview.match?(/(?<![\p{Alnum}_])#{Regexp.escape(term)}(?![\p{Alnum}_])/u)
      else
        @preview.include?(term)
      end
    end
  end
end
