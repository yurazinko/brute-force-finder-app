# frozen_string_literal: true

module QuickSearch
  class Runner
    ENGINE_LABELS = {
      "Yacy" => "YaCy",
      "Searxng" => "SearXNG",
      "Fourget" => "4get",
      "Degoog" => "DeGoog"
    }.freeze

    def initialize(token:, user_id:)
      @token = token
      @user_id = user_id
    end

    def call
      quick_search = Store.fetch(@token, user_id: @user_id)
      return unless quick_search

      process_search(quick_search)
    rescue StandardError => e
      handle_failure(e)
    end

    private

    def process_search(quick_search)
      query = quick_search.fetch("query")
      builder = build_result_builder(query)
      update_status(status: "processing", message: "Starting search engines…", active_engine: nil)

      raw_results, summary = collect_and_publish(query)
      ranked_results = QuickSearch::ResultSorter.call(builder.build(raw_results))
      selected_results = ranked_results.first(QuickSearch::ResultBuilder::MAX_RESULTS)
      persist_results(selected_results)
      finish_or_schedule_verification(selected_results.size, summary)
    end

    def collect_and_publish(query)
      raw_results = []
      summary = collect_results(QueryFormatter.call(query)) do |batch, collector_name|
        raw_results.concat(Array(batch))
        engine = engine_label(collector_name)
        update_status(
          active_engine: engine,
          message: "#{engine} returned #{Array(batch).size} raw results; ranking after all engines finish…"
        )
      end
      [raw_results, summary]
    end

    def build_result_builder(query)
      engine_query = QueryFormatter.call(query)
      user = User.find_by(id: @user_id) if @user_id.present?
      search = build_transient_search(user, query, engine_query)
      prompt = Prompt.new(search: search, full_query_text: engine_query, status: "active")

      ResultBuilder.new(prompt: prompt)
    end

    def collect_results(engine_query, &)
      SearchEngines::ResultsCollector.call(
        engine_query,
        { disabled_engines: [:yacy] },
        on_engine_start: ->(collector_class) { engine_started(collector_class) },
        &
      )
    end

    def handle_failure(error)
      Rails.logger.error("[QuickSearch::Runner] Search #{@token} failed: #{error.class}: #{error.message}")
      update_status(
        status: "failed",
        active_engine: nil,
        message: "The search failed. Please try again.",
        error: error.message,
        completed_at: Time.current.iso8601
      )
    end

    def build_transient_search(user, query, engine_query)
      Search.new(
        user: user,
        title: query.truncate(80),
        query_conditions: engine_query,
        status: "processing",
        relevance_mode: Search::DEFAULT_RELEVANCE_MODE
      )
    end

    def persist_results(results)
      results.each_slice(50) do |batch|
        Store.append_results(@token, batch.map { |result| serializable_attributes(result) })
        batch.each { |result| Broadcaster.result(@token, result) }
      end

      update_status(results_count: results.size) unless results.empty?
    end

    def engine_started(collector_class)
      label = engine_label(collector_class.name)
      update_status(active_engine: label, message: "Searching with #{label}…")
    end

    def engine_label(collector_name)
      key = collector_name.to_s.split("::")[1].to_s
      ENGINE_LABELS.fetch(key, key.presence || "search engine")
    end

    def finish_or_schedule_verification(result_count, summary)
      pending_results = Store.results(@token, user_id: @user_id).select do |result|
        result["verification_status"] == "pending"
      end

      if pending_results.any?
        state = Store.begin_verifications!(@token, pending_results.size)
        Broadcaster.status(@token, state) if state
        enqueue_verification_jobs(pending_results)
      else
        update_status(QuickSearch::CompletionStatus.call(result_count, summary))
      end
    end

    def enqueue_verification_jobs(results)
      results.each do |result|
        QuickSearches::ResultVerificationJob.perform_async(@token, @user_id, result.fetch("url_hash"))
      rescue StandardError => e
        Rails.logger.error("[QuickSearch::Runner] Could not enqueue verification: #{e.message}")
        mark_verification_failed(result.fetch("url_hash"))
      end
    end

    def mark_verification_failed(url_hash)
      updated = Store.update_result!(
        @token,
        url_hash: url_hash,
        attributes: {
          verification_status: "unverified_error",
          relevance_score: 0,
          matched_keywords: []
        }
      )
      Broadcaster.replace_result(@token, build_result(updated)) if updated
      state = Store.complete_verification!(@token, url_hash: url_hash)
      Broadcaster.status(@token, state) if state
    end

    def update_status(attributes)
      data = Store.update!(@token, attributes)
      Broadcaster.status(@token, data) if data
      data
    end

    def serializable_attributes(result)
      result.attributes.slice(*Store::RESULT_FIELDS)
    end

    def build_result(attributes)
      result = Result.new(attributes)
      search_data = Store.fetch(@token, user_id: @user_id)
      return result unless search_data

      user = User.find_by(id: @user_id) if @user_id.present?
      result.search = build_transient_search(
        user,
        search_data.fetch("query"),
        QueryFormatter.call(search_data.fetch("query"))
      )
      result
    end
  end
end
