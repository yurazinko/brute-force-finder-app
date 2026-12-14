# frozen_string_literal: true

module Results
  class ResultFilter
    attr_reader :rank_result, :matched_pattern, :candidate_source

    def initialize(result, prompt, search = nil)
      @result = result.with_indifferent_access
      @prompt = prompt
      @target = prompt&.target
      @search = search || (prompt.search if prompt.respond_to?(:search))
      @url = @result[:url]
      @parsed_query = DorkParser.parse(prompt&.full_query_text)
      @keyword_groups = @parsed_query.groups
      @rank_result = nil
      @matched_pattern = nil
      @candidate_source = nil
    end

    def valid?
      return false unless valid_target_url?
      return true if title_or_url_candidate?

      preview_candidate?
    end

    private

    def valid_target_url?
      @url.present? && target_matches? && !excluded_site?
    end

    def excluded_site?
      ExcludedSiteMatcher.matches?(@url, @parsed_query.excluded_sites)
    end

    def title_or_url_candidate?
      candidate_rank = RelevanceRanker.call(
        @result,
        title_and_url_text,
        @keyword_groups,
        @url,
        excluded_terms: @parsed_query.excluded_terms,
        **ranker_options
      )
      @rank_result = pending_candidate_rank(candidate_rank)
      return false unless @rank_result.valid?

      @candidate_source = :title_or_url
      true
    end

    def preview_candidate?
      return false unless preview_hint?

      # Do not copy preview matches into matched_keywords or relevance_score.
      # A preview-only candidate starts neutral and remains pending until the
      # fetched page's extracted main content is ranked by VerificationJob.
      @candidate_source = :preview
      @rank_result = preview_candidate_rank
      true
    end

    def target_matches?
      return true if @target&.domain.blank?

      matcher = UrlMatcher.new(@url, @target)
      return false unless matcher.domain_matches?

      @matched_pattern = matcher.matched_pattern
      !(matcher.active_patterns? && @matched_pattern.nil?)
    end

    def ranker_options
      @search.respond_to?(:strict_mode?) ? { strict_mode: @search.strict_mode? } : {}
    end

    # The title and URL are trusted candidate metadata. They may contribute
    # provisional signals, but the result is still marked pending until the
    # fetched page's extracted main content is checked.
    def title_and_url_text
      [@result[:title], url_path].compact.join(" ")
    end

    def url_path
      Addressable::URI.parse(@url.to_s).path
    rescue Addressable::URI::InvalidURIError
      nil
    end

    def preview_hint?
      PreviewCandidateDetector.call(
        @result[:content], @keyword_groups, excluded_terms: @parsed_query.excluded_terms
      )
    end

    def pending_candidate_rank(candidate_rank)
      return candidate_rank if @keyword_groups.empty?

      RelevanceRanker::RankResult.new(
        relevance_score: candidate_rank.relevance_score,
        matched_keywords: candidate_rank.matched_keywords,
        verification_status: "pending",
        valid?: candidate_rank.valid?,
        primary_group_missing: candidate_rank.primary_group_missing
      )
    end

    def preview_candidate_rank
      RelevanceRanker::RankResult.new(
        relevance_score: 0,
        matched_keywords: [],
        verification_status: "pending",
        valid?: true
      )
    end
  end
end
