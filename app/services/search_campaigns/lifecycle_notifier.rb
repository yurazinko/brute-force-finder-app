# frozen_string_literal: true

module SearchCampaigns
  class LifecycleNotifier
    include Rls::Context

    def self.broadcast_metrics(search, counts, new_results: [])
      broadcast_new_results(search, new_results)
      broadcast_counters(search, counts)
    end

    def self.broadcast_new_results(search, new_results)
      new(search).broadcast_new_results(new_results)
    end

    def self.broadcast_counters(search, counts)
      new(search).broadcast_counters(counts)
    end

    def self.broadcast_result_update(result)
      new(result.search).broadcast_result_update(result)
    end

    def self.broadcast_status(search, message = nil)
      new(search).broadcast_status(message)
    end

    def initialize(search)
      @search = search
    end

    def broadcast_new_results(new_results)
      result_ids = Array(new_results).filter_map { |result| result&.id }
      result_ids.uniq!
      return if result_ids.empty?

      after_commit_broadcast("Result batch") { broadcast_persisted_results(result_ids) }
    rescue StandardError => e
      Rails.logger.error("[SearchCampaigns::LifecycleNotifier] Result batch broadcast failed: #{e.class}: #{e.message}")
    end

    def broadcast_result_update(result)
      result_id = result&.id
      return if result_id.blank?

      after_commit_broadcast("Result update") { broadcast_persisted_result(result_id) }
    rescue StandardError => e
      Rails.logger.error(
        "[SearchCampaigns::LifecycleNotifier] Result update broadcast failed: #{e.class}: #{e.message}"
      )
    end

    def broadcast_counters(counts)
      Turbo::StreamsChannel.broadcast_render_to(
        @search, :results,
        template: "searches/broadcast_counters",
        locals: { counts: counts }
      )
    rescue StandardError => e
      Rails.logger.error("[SearchCampaigns::LifecycleNotifier] Counter broadcast failed: #{e.message}")
    end

    def broadcast_status(message = nil)
      broadcast_status_content
      broadcast_message_update(message) if message
    rescue StandardError => e
      Rails.logger.error("[SearchCampaigns::LifecycleNotifier] Status broadcast failed: #{e.message}")
    end

    private

    # Prompt processing and result persistence run inside the RLS Sidekiq
    # transaction. Broadcasting before that transaction commits can race the
    # browser render or other workers. Re-enter the owning tenant after commit.
    def broadcast_persisted_results(result_ids)
      records = Result.where(search_id: @search.id, id: result_ids).index_by(&:id)
      persisted_results = result_ids.filter_map { |id| records[id] }
      return if persisted_results.empty?

      Turbo::StreamsChannel.broadcast_render_to(
        @search, :results,
        template: "searches/broadcast_new_results",
        locals: { search: @search, new_results: persisted_results }
      )
    end

    def broadcast_persisted_result(result_id)
      fresh_result = Result.find_by(id: result_id, search_id: @search.id)
      return unless fresh_result

      Turbo::StreamsChannel.broadcast_render_to(
        @search, :results,
        template: "searches/broadcast_result_update",
        locals: { search: @search, result: fresh_result }
      )
      CountersRefreshScheduler.schedule(@search)
    end

    def after_commit_broadcast(label, &)
      ActiveRecord.after_all_transactions_commit do
        with_rls_user(@search.user_id, &)
      rescue StandardError => e
        Rails.logger.error(
          "[SearchCampaigns::LifecycleNotifier] #{label} broadcast failed after commit: #{e.class}: #{e.message}"
        )
      end
    end

    def broadcast_status_content
      # Update only lifecycle chrome. Replacing the whole status panel also
      # replaces live_tracker_message and erases the latest per-source message.
      Turbo::StreamsChannel.broadcast_replace_to(
        @search, :results,
        target: "#{ActionView::RecordIdentifier.dom_id(@search)}_badge",
        partial: "searches/status_badge",
        locals: { search: @search }
      )
      Turbo::StreamsChannel.broadcast_update_to(
        @search, :results,
        target: "search_lifecycle_indicator",
        partial: "searches/status_indicator",
        locals: { search: @search }
      )
    end

    def broadcast_message_update(message)
      Turbo::StreamsChannel.broadcast_render_to(
        @search, :results,
        template: "searches/update_status",
        locals: { message: message }
      )
    end
  end
end
