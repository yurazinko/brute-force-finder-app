# frozen_string_literal: true

module Results
  class LessRelevantCondition
    def self.call(search)
      new(search).call
    end

    def initialize(search)
      @search = search
    end

    def call
      return search_condition if @search

      global_condition
    end

    private

    def search_condition
      @search.strict_mode? ? strict_condition : balanced_condition
    end

    def strict_condition
      threshold = Result::RELEVANCE_THRESHOLD
      Arel.sql(<<~SQL.squish)
        CASE WHEN results.verification_status <> 'verified' OR
             results.relevance_score < #{threshold} THEN 1 ELSE 0 END
      SQL
    end

    def balanced_condition
      Arel.sql(<<~SQL.squish)
        CASE WHEN results.verification_status <> 'verified' OR
             results.relevance_score <= 0 THEN 1 ELSE 0 END
      SQL
    end

    def global_condition
      threshold = Result::RELEVANCE_THRESHOLD
      Arel.sql(<<~SQL.squish)
        CASE WHEN results.verification_status <> 'verified' THEN 1
             WHEN searches.relevance_mode = 'strict' THEN
             CASE WHEN results.relevance_score < #{threshold} THEN 1 ELSE 0 END
             ELSE CASE WHEN results.relevance_score <= 0 THEN 1 ELSE 0 END END
      SQL
    end
  end
end
