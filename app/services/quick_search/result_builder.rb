# frozen_string_literal: true

module QuickSearch
  class ResultBuilder
    MAX_RESULTS = 100

    attr_reader :count

    def initialize(prompt:)
      @prompt = prompt
      @search = prompt.search
      @seen_hashes = Set.new
      @count = 0
    end

    def build(raw_results)
      Array(raw_results).each_with_object([]) do |raw_result, built|
        result = build_single_result(raw_result)
        next unless result

        built << result
        @count += 1
      end
    end

    private

    attr_reader :prompt, :search, :seen_hashes

    def build_single_result(raw_result)
      item = normalized_item(raw_result)
      return unless item

      filter = Results::ResultFilter.new(item, prompt, search)
      return unless filter.valid?

      build_unique_result(item, filter.rank_result)
    rescue URI::InvalidURIError, TypeError => e
      Rails.logger.debug { "[QuickSearch::ResultBuilder] Skipping malformed result: #{e.message}" }
      nil
    end

    def normalized_item(raw_result)
      item = raw_result.with_indifferent_access
      normalized_url = Utils::UrlNormalizer.normalize(item[:url])
      fetch_url = Utils::UrlNormalizer.fetch_url(item[:url])
      return if normalized_url.blank? || fetch_url.blank?

      item[:url] = fetch_url
      item
    end

    def build_unique_result(item, rank)
      fetch_url = item[:url]
      url_hash = Utils::UrlNormalizer.hash(fetch_url)
      return unless url_hash.present? && seen_hashes.add?(url_hash)

      instantiate_result(item, fetch_url, url_hash, rank)
    end

    def instantiate_result(item, fetch_url, url_hash, rank)
      Result.new(result_attributes(item, fetch_url, url_hash, rank)).tap do |record|
        record.search = search
      end
    end

    def result_attributes(item, fetch_url, url_hash, rank)
      now = Time.current
      {
        url: fetch_url,
        url_hash: url_hash,
        title: item[:title],
        content: item[:content],
        engine: item[:engine],
        status: "unread",
        acknowledged: false,
        **rank_attributes(rank),
        created_at: now,
        updated_at: now
      }
    end

    def rank_attributes(rank)
      {
        relevance_score: rank.relevance_score,
        matched_keywords: rank.matched_keywords,
        verification_status: rank.verification_status
      }
    end
  end
end
