# frozen_string_literal: true

module Results
  class BatchPersister
    include Rls::Context

    BATCH_SIZE = 100
    UI_ATTRIBUTES = %i[id search_id url url_hash title content engine status acknowledged
                       relevance_score verification_status matched_keywords target_domain target_pattern
                       created_at].freeze
    ON_DUPLICATE_SQL = Arel.sql(<<~SQL.squish)
      title = EXCLUDED.title,
      content = EXCLUDED.content,
      engine = EXCLUDED.engine,
      matched_keywords = CASE
        WHEN results.verification_status <> 'pending'
          AND EXCLUDED.verification_status = 'pending'
        THEN results.matched_keywords
        ELSE EXCLUDED.matched_keywords
      END,
      relevance_score = CASE
        WHEN results.verification_status <> 'pending'
          AND EXCLUDED.verification_status = 'pending'
        THEN results.relevance_score
        ELSE EXCLUDED.relevance_score
      END,
      verification_status = CASE
        WHEN results.verification_status <> 'pending'
          AND EXCLUDED.verification_status = 'pending'
        THEN results.verification_status
        ELSE EXCLUDED.verification_status
      END,
      updated_at = EXCLUDED.updated_at
    SQL

    def self.call(search, prompt, result_records) = new(search, prompt, result_records).call

    def initialize(search, prompt, result_records)
      @search = search
      @search_id = search.id
      @prompt =  prompt
      @target = prompt&.target
      @result_records = result_records
    end

    def call
      return empty_result if @result_records.blank?

      with_rls_user(tenant_id) { persist_all_batches }
    end

    private

    def empty_result
      { raw_count: 0, new_count: 0, persisted_results: [], new_results: [], verification_result_ids: [] }
    end

    def tenant_id
      active_tenant_id = self.class.current_rls_user_id
      search_tenant_id = @search.user_id
      validate_tenant_ownership!(active_tenant_id, search_tenant_id)
      search_tenant_id.presence || active_tenant_id
    end

    def validate_tenant_ownership!(active_tenant_id, search_tenant_id)
      return unless active_tenant_id.present? && search_tenant_id.present?
      return if active_tenant_id.to_s == search_tenant_id.to_s

      raise Rls::Context::StaleTenantContextError, "Search owner does not match the active RLS tenant"
    end

    def persist_all_batches
      totals = batch_totals
      prepare_and_deduplicate(@result_records).each_slice(BATCH_SIZE) do |batch|
        accumulate_batch(batch, totals)
      end

      batch_result(totals)
    end

    def batch_totals
      { new_count: 0, persisted_results: [], new_results: [], verification_ids: [] }
    end

    def accumulate_batch(batch, totals)
      new_count, persisted, new_results, verification_ids = process_batch(batch)
      totals[:new_count] += new_count
      totals[:persisted_results].concat(persisted)
      totals[:new_results].concat(new_results)
      totals[:verification_ids].concat(verification_ids)
    end

    def batch_result(totals)
      totals.slice(:new_count, :persisted_results, :new_results).merge(
        raw_count: @result_records.size,
        verification_result_ids: totals[:verification_ids].uniq
      )
    end

    def prepare_and_deduplicate(records)
      records.each_with_object({}) do |record, acc|
        normalized = record.with_indifferent_access.symbolize_keys
        hash = normalized[:url_hash]
        acc[hash] ||= normalized if hash.present?
      end.values
    end

    def process_batch(batch)
      existing = fetch_existing_records(batch)
      persisted, new_results, verification_ids = persist_records!(batch, existing)
      [calculate_new_records(batch, existing), persisted, new_results, verification_ids]
    end

    def persist_records!(batch, existing)
      existing_search_hashes = existing.each_with_object(Set.new) do |(search_id, h, _), set|
        set << h if search_id == @search_id
      end
      global_ack = existing.each_with_object(Set.new) { |(_, h, ack), set| set << h if ack == true }

      payload_builder = PayloadBuilder.new(
        search_id: @search_id,
        target: @target,
        global_ack_set: global_ack
      )
      enriched_records = batch.map { |record| payload_builder.call(record) }
      UpsertExecutor.new(@search).call(enriched_records, existing_search_hashes)
    end

    def fetch_existing_records(batch)
      hashes = batch.filter_map { |r| r[:url_hash] }
      hashes = hashes.uniq
      return [] if hashes.empty?

      Result.unscoped.joins(:search)
            .where(searches: { user_id: @search.user_id })
            .where(url_hash: hashes)
            .pluck(:search_id, :url_hash, :acknowledged)
    end

    def calculate_new_records(batch, existing)
      search_hashes = existing.each_with_object(Set.new) { |(id, h), set| set << h if id == @search_id }
      batch.count { |r| search_hashes.exclude?(r[:url_hash]) }
    end
  end
end
