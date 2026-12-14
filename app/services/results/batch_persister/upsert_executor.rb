# frozen_string_literal: true

module Results
  class BatchPersister
    class UpsertExecutor
      def initialize(search)
        @search = search
      end

      def call(enriched_records, existing_search_hashes)
        inserted_rows = upsert_records(enriched_records)
        new_rows = inserted_rows.reject { |row| existing_search_hashes.include?(row[:url_hash]) }
        persisted_results = fetch_persisted_results(inserted_rows)
        new_ids = new_rows.filter_map { |row| row[:id] }.to_set
        new_results = persisted_results.select { |result| new_ids.include?(result.id) }

        [persisted_results, new_results, verification_result_ids(new_rows)]
      end

      private

      def upsert_records(enriched_records)
        result_data = nil
        ActiveRecord::Base.transaction(requires_new: true) do
          result_data = Result.upsert_all(
            enriched_records,
            unique_by: %i[search_id url_hash],
            on_duplicate: BatchPersister::ON_DUPLICATE_SQL,
            record_timestamps: false,
            returning: %i[id url_hash verification_status]
          )
        end
        result_data.rows.map { |id, url_hash, status| { id: id, url_hash: url_hash, status: status } }
      end

      def fetch_persisted_results(inserted_rows)
        inserted_ids = inserted_rows.pluck(:id)
        Result.select(BatchPersister::UI_ATTRIBUTES)
              .where(id: inserted_ids, acknowledged: [false, @search.show_acknowledged].uniq)
              .to_a
      end

      def verification_result_ids(inserted_rows)
        inserted_rows.filter_map do |row|
          next unless row[:status] == "pending" || row[:status].to_s.start_with?("unverified")

          row[:id]
        end
      end
    end
  end
end
