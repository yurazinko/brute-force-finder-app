# frozen_string_literal: true

module Results
  # Builds display-only keyword signals for result cards.
  #
  # Search-engine previews are untrusted metadata: they can explain why a result
  # was discovered, but must never affect its score or verification verdict.
  class ResultSignalPresenter
    Presentation = Struct.new(:label, :keywords, :source, keyword_init: true)

    def self.call(result, search: nil)
      new(result, search: search).call
    end

    def initialize(result, search: nil)
      @result = result
      @search = search || result.search
      @preview = result.content.to_s[0, PreviewCandidateDetector::MAX_PREVIEW_CHARACTERS]
    end

    def call
      stored_keywords = Array(@result.matched_keywords).filter_map(&:presence)
      return presentation(label_for_status, stored_keywords, "stored") if stored_keywords.any?
      return presentation(label_for_status, [], "none") unless unverified?

      preview_matches = preview_keywords
      if preview_matches.any?
        return presentation("Search preview signals (unverified):", preview_matches, "search-preview")
      end

      presentation(label_for_status, [], "none")
    end

    private

    def unverified?
      @result.verification_status.to_s.start_with?("unverified")
    end

    def label_for_status
      case @result.verification_status.to_s
      when "pending" then "Preview / Metadata signals:"
      when "verified" then "Page matches:"
      when "mismatch" then "Fetched page signals:"
      else "Recovered page signals:"
      end
    end

    def preview_keywords
      return [] if @preview.blank? || @search.blank?

      parsed_query = DorkParser.parse(@search.query_conditions)
      return [] if parsed_query.groups.empty? || excluded_preview?(parsed_query)

      matches = parsed_query.groups.filter_map do |group|
        KeywordMatcher.first_match(@preview, group)
      end

      matches.uniq
    end

    def excluded_preview?(parsed_query)
      parsed_query.excluded_terms.any? do |term|
        KeywordMatcher.include?(@preview, term)
      end
    end

    def presentation(label, keywords, source)
      Presentation.new(label: label, keywords: keywords, source: source)
    end
  end
end
