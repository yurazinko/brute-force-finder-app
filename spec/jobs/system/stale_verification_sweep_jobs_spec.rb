# frozen_string_literal: true

require "rails_helper"
require "sidekiq/testing"
require_relative "../../support/system_test_helpers"

RSpec.describe "Stale verification sweep jobs", type: :job do
  let!(:user) { create(:user) }
  let(:search) { create(:search, user: user) }

  before do
    Sidekiq::Testing.fake!
    Results::StaleVerificationSweepJob.jobs.clear
    Results::VerificationJob.jobs.clear
  end

  it "fans the system sweep out to each user without loading results outside a tenant" do
    other_user = create(:user)

    System::StaleVerificationSweepJob.perform_async
    perform_next_sidekiq_job(System::StaleVerificationSweepJob, queue: "system")

    expect(Results::StaleVerificationSweepJob.jobs.map { |job| job.fetch("args") })
      .to match_array([[user.id], [other_user.id]])
  end

  it "re-enqueues stale candidates for the selected tenant and ignores fresh or terminal results" do
    stale_results = %w[pending unverified_error unverified_captcha unverified_degraded].map do |status|
      create_result(status, updated_at: 31.minutes.ago)
    end
    create_result("pending", updated_at: 5.minutes.ago)
    create_result("verified", updated_at: 31.minutes.ago)
    create_result("mismatch", updated_at: 31.minutes.ago)
    other_user = create(:user)
    other_search = create(:search, user: other_user)
    create(:result, search: other_search, verification_status: "pending")
      .update_columns(updated_at: 31.minutes.ago)

    Results::StaleVerificationSweepJob.perform_async(user.id)
    payload = perform_next_sidekiq_job(Results::StaleVerificationSweepJob, queue: "verifications")

    expect(payload.fetch("rls_user_id")).to eq(user.id)
    expect(Results::VerificationJob.jobs.map { |job| job.fetch("args") })
      .to match_array(stale_results.map { |result| [result.id, user.id] })
    expect(Results::VerificationJob.jobs.map { |job| job.fetch("rls_user_id") }.uniq)
      .to eq([user.id])
  end

  private

  def create_result(status, updated_at:)
    result = create(:result, search: search, verification_status: status)
    result.update_columns(updated_at: updated_at)
    result
  end
end
