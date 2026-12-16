# frozen_string_literal: true

module SearchCampaigns
  class ResultHandler
    def self.call(prompt, raw_results) = new(prompt, raw_results).call

    def initialize(prompt, raw_results)
      @prompt = prompt
      @search = prompt.search
      @raw_results = raw_results
      @scraped_data = raw_results.try(:[], :data) || []
    end

    def call
      return { raw_count: 0, new_count: 0 } if @scraped_data.blank?

      metrics, total = process_and_persist_batch
      # Register the append broadcast first. The verification jobs are queued
      # only after the append has been published, so a fast verifier cannot
      # broadcast a card replacement before the card exists in the DOM.
      SearchCampaigns::LifecycleNotifier.broadcast_new_results(@search, metrics[:new_results])
      Results::VerificationJob.enqueue_after_commit(metrics[:verification_result_ids], @search.user_id)
      build_response(metrics, total)
    rescue StandardError => e
      report_and_reraise(e)
    end

    private

    def process_and_persist_batch
      result_records = Results::DataTransformer.process(@search, @scraped_data, @prompt)
      metrics = Results::BatchPersister.call(@search, @prompt, result_records)
      @search.results.reset
      # Preserve Counters#total semantics: the total includes all statuses and
      # relevance bands after time-frame/keyword filtering. Query#filtered_scope
      # intentionally applies only those two filters (not tab/relevance filters).
      total = Results::Query.new(@search.results, filter_options, search: @search)
                            .filtered_scope.unscope(:order).count
      SearchCampaigns::CountersRefreshScheduler.schedule(@search)
      [metrics, total]
    end

    def build_response(metrics, total)
      { raw_count: metrics[:raw_count], new_count: metrics[:new_count], total: total }
    end

    def report_and_reraise(error)
      begin
        Rails.error.report(
          error,
          handled: false,
          severity: :error,
          context: { prompt_id: @prompt.id, search_id: @search.id }
        )
      rescue StandardError => e
        Rails.logger.error("[Search::ResultHandler] Error reporter failed: #{e.message}")
      end

      Rails.logger.error("[Search::ResultHandler] Failed for Prompt##{@prompt.id}: #{error.message}")
      raise error
    end

    def filter_options
      {
        status: "unread",
        time_frame: @search.time_frame,
        sort: Results::Query::DEFAULT_SORT,
        show_acknowledged: @search.show_acknowledged,
        show_less_relevant: false
      }
    end
  end
end
