# frozen_string_literal: true

module QuickSearches
  class ActivationJob < ApplicationJob
    sidekiq_options queue: :scraping, retry: 0

    def self.rls_tenant_optional? = true

    def perform(token, user_id)
      QuickSearch::Runner.new(token: token, user_id: user_id).call
    end
  end
end
