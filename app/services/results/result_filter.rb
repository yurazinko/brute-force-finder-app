# frozen_string_literal: true

module Results
  class ResultFilter
    attr_reader :rank_result, :matched_pattern

    def initialize(result, prompt, search = nil)
      @result = result.with_indifferent_access
      @prompt = prompt
      @target = prompt&.target
      @search = search || (prompt.search if prompt.respond_to?(:search))
      @url = @result[:url]
      @keyword_groups = DorkParser.parse_groups(prompt&.full_query_text)
      @rank_result = nil
      @matched_pattern = nil
    end

    def valid?
      return false if @url.blank?
      return false unless target_matches?

      candidate_rank = RelevanceRanker.call(
        @result,
        title_and_url_text,
        @keyword_groups,
        @url,
        **ranker_options
      )
      @rank_result = pending_candidate_rank(candidate_rank)
      @rank_result.valid?
    end

    private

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

    # Search-engine preview content is untrusted metadata. It may contain
    # snippets assembled from sidebars, footers, recommendations and unrelated
    # page sections, so it must never influence candidate relevance or page
    # verification. Only the result title and URL may be used before fetching
    # and extracting the actual page content.
    def title_and_url_text
      [@result[:title], @url].compact.join(" ")
    end

    def pending_candidate_rank(candidate_rank)
      return candidate_rank if @keyword_groups.empty?

      RelevanceRanker::RankResult.new(
        relevance_score: candidate_rank.relevance_score,
        matched_keywords: candidate_rank.matched_keywords,
        verification_status: "pending",
        valid?: candidate_rank.valid?
      )
    end
  end
end
