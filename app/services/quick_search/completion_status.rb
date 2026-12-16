# frozen_string_literal: true

module QuickSearch
  class CompletionStatus
    def self.call(result_count, summary)
      {
        status: final_status(result_count, summary),
        engines_finished: true,
        active_engine: nil,
        results_count: result_count,
        failed_engines: Array(summary[:failed_engines]).uniq,
        error: summary[:error],
        message: completion_message(result_count, summary),
        completed_at: Time.current.iso8601
      }
    end

    def self.final_status(result_count, summary)
      result_count.zero? && summary[:error].present? ? "failed" : "completed"
    end
    private_class_method :final_status

    def self.completion_message(result_count, summary)
      return "Search complete — #{result_count} #{'result'.pluralize(result_count)} found." if result_count.positive?

      summary[:error].presence || "Search complete — no relevant results found."
    end
    private_class_method :completion_message
  end
end
