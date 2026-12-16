# frozen_string_literal: true

module Results
  class BatchPersister
    class PayloadBuilder
      def initialize(search_id:, target:, global_ack_set:)
        @search_id = search_id
        @target = target
        @global_ack_set = global_ack_set
      end

      def call(record)
        record.slice(:url, :url_hash, :title, :content, :engine).merge(
          owner_attributes(record),
          target_attributes(record),
          timestamp_attributes(record)
        )
      end

      private

      def owner_attributes(record)
        {
          search_id: @search_id,
          status: record[:status] || "unread",
          acknowledged: @global_ack_set.include?(record[:url_hash]),
          relevance_score: record[:relevance_score] || 0,
          matched_keywords: record[:matched_keywords] || [],
          verification_status: record[:verification_status] || "pending"
        }
      end

      def target_attributes(record)
        {
          target_id: @target&.id,
          target_domain: @target&.domain,
          target_pattern: record[:target_pattern]
        }
      end

      def timestamp_attributes(record)
        current_time = Time.current
        { created_at: record[:created_at] || current_time, updated_at: record[:updated_at] || current_time }
      end
    end
  end
end
