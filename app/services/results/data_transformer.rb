# frozen_string_literal: true

module Results
  class DataTransformer
    def self.process(search, raw_results, prompt)
      new(search, raw_results, prompt).process
    end

    def initialize(search, raw_results, prompt)
      @search = search
      @search_id = search.id
      @raw_results = raw_results || []
      @prompt = prompt
      @target = prompt&.target
      @now = Time.current
      @target_configs = fetch_target_configs
    end

    def process
      @raw_results.each_with_object([]) do |raw_result, records|
        result = raw_result.with_indifferent_access
        filter = ResultFilter.new(result, @prompt, @search)
        next unless filter.valid?

        clean_url = Utils::UrlNormalizer.normalize(result[:url], target_configs: @target_configs)
        fetch_url = Utils::UrlNormalizer.fetch_url(result[:url])
        next if clean_url.blank? || fetch_url.blank?

        records << build_record(fetch_url, result, filter.rank_result, filter.matched_pattern)
      end
    end

    private

    def fetch_target_configs
      Target.joins(:prompts)
            .where(prompts: { search_id: @search_id })
            .pluck(:domain, :allow_query_strings)
            .each_with_object({}) do |(domain, allow_query), configs|
              next if domain.blank?

              clean_host = Utils::UrlNormalizer.clean_domain_string(domain)
              configs[clean_host] = allow_query if clean_host.present?
            end
    end

    def build_record(fetch_url, result, rank_result, matched_pattern)
      {
        search_id: @search_id,
        url: fetch_url,
        url_hash: normalized_hash(result),
        title: result[:title],
        content: result[:content],
        engine: result[:engine],
        **rank_attributes(rank_result),
        **target_attributes(matched_pattern),
        created_at: @now,
        updated_at: @now
      }
    end

    def normalized_hash(result)
      Utils::UrlNormalizer.hash(result[:url], target_configs: @target_configs)
    end

    def rank_attributes(rank_result)
      {
        relevance_score: rank_result.relevance_score,
        matched_keywords: rank_result.matched_keywords,
        verification_status: rank_result.verification_status
      }
    end

    def target_attributes(matched_pattern)
      { target_domain: @target&.domain, target_pattern: matched_pattern&.path_pattern }
    end
  end
end
