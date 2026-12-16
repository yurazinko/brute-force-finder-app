# frozen_string_literal: true

module SearchCampaigns
  class QuickSearchResultsImporter
    IMPORTABLE_STATUSES = %w[unread watched interesting garbage].freeze

    def initialize(search:, token:)
      @search = search
      @token = token
    end

    def call
      quick_search = QuickSearch::Store.fetch(token)
      return unless importable_quick_search?(quick_search)

      rows = QuickSearch::Store.results(token).filter_map { |attributes| import_attributes(attributes) }
      return 0 if rows.empty?

      inserted = search.results.insert_all(
        rows,
        unique_by: :index_results_on_search_id_and_url_hash,
        returning: %w[id verification_status]
      )
      enqueue_verification(inserted.rows)
      inserted.rows.size
    end

    private

    attr_reader :search, :token

    def importable_quick_search?(quick_search)
      return false unless quick_search && quick_search["status"] == "completed"

      owner_id = quick_search["user_id"]
      owner_id.blank? || owner_id.to_s == search.user_id.to_s
    end

    def import_attributes(raw_attributes)
      attributes = raw_attributes.stringify_keys
      return if attributes["url"].blank? || attributes["url_hash"].blank?

      filter = Results::ResultFilter.new(attributes, campaign_prompt, search)
      return unless filter.valid?

      build_row(attributes, filter.rank_result)
    end

    def campaign_prompt
      @campaign_prompt ||= Prompt.new(search: search, full_query_text: search.query_conditions)
    end

    def build_row(attributes, rank)
      imported_result_attributes(attributes).merge(
        import_metadata(attributes, rank),
        import_timestamps(attributes)
      )
    end

    def imported_result_attributes(attributes)
      attributes.slice("url", "url_hash", "title", "content", "engine").symbolize_keys
    end

    def import_metadata(attributes, rank)
      {
        status: normalize_status(attributes["status"]),
        acknowledged: ActiveModel::Type::Boolean.new.cast(attributes["acknowledged"]),
        relevance_score: conservative_score(attributes["relevance_score"], rank.relevance_score),
        matched_keywords: display_matched_keywords(rank.matched_keywords, attributes).uniq,
        verification_status: rank.verification_status,
        search_id: search.id
      }
    end

    def import_timestamps(attributes)
      now = Time.current
      {
        created_at: parse_created_at(attributes["created_at"]),
        updated_at: now
      }
    end

    # Keep the original display casing when a matched term appears in the
    # result title or URL. Never inspect the search-engine preview (`content`)
    # here: it is untrusted metadata and must not affect matching or display.
    def display_matched_keywords(keywords, attributes)
      title_and_url = [attributes["title"], attributes["url"]].compact.join(" ")

      Array(keywords).filter_map do |keyword|
        value = keyword.to_s
        next if value.blank?

        match = title_and_url.match(/#{Regexp.escape(value)}/i)
        match ? match[0] : value
      end
    end

    def conservative_score(previous_score, campaign_score)
      return campaign_score.to_i if previous_score.nil?

      [previous_score.to_i, campaign_score.to_i].min
    end

    def enqueue_verification(inserted_rows)
      pending_ids = inserted_rows.filter_map do |row|
        id, status = row
        id if status == "pending"
      end
      Results::VerificationJob.enqueue_after_commit(pending_ids, search.user_id)
    end

    def normalize_status(raw_status)
      status = raw_status.to_s
      IMPORTABLE_STATUSES.include?(status) ? status : "unread"
    end

    def parse_created_at(value)
      return Time.current if value.blank?

      Time.zone.parse(value.to_s) || Time.current
    rescue ArgumentError, TypeError
      Time.current
    end
  end
end
