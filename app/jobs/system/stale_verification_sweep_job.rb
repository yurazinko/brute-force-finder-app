# frozen_string_literal: true

module System
  # Runs without a tenant context only long enough to enumerate tenants. All
  # result reads happen in the tenant-scoped job below.
  class StaleVerificationSweepJob < ApplicationJob
    include Rls::Context

    sidekiq_options queue: :system, retry: 3

    def self.rls_tenant_optional? = true

    def perform
      User.find_each do |user|
        Results::StaleVerificationSweepJob.perform_async(user.id)
      end
    end
  end
end
