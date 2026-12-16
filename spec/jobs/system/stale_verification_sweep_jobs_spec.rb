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

  it "enqueues stale pending results and due retries for the selected tenant only" do
    stale_pending = create_result("pending", updated_at: 31.minutes.ago)
    due_retries = %w[unverified_error unverified_captcha unverified_degraded].map do |status|
      create_result(status, updated_at: 3.days.ago, next_verification_at: 1.minute.ago)
    end
    create_result("pending", updated_at: 5.minutes.ago)
    create_result("verified", updated_at: 31.minutes.ago, next_verification_at: 1.minute.ago)
    create_result("mismatch", updated_at: 31.minutes.ago, next_verification_at: 1.minute.ago)
    other_user = create(:user)
    other_search = create(:search, user: other_user)
    create(:result, search: other_search, verification_status: "pending")
      .update_columns(updated_at: 31.minutes.ago)

    Results::StaleVerificationSweepJob.perform_async(user.id)
    payload = perform_next_sidekiq_job(Results::StaleVerificationSweepJob, queue: "verifications")

    expect(payload.fetch("rls_user_id")).to eq(user.id)
    expect(Results::VerificationJob.jobs.map { |job| job.fetch("args") })
      .to match_array(([stale_pending] + due_retries).map { |result| [result.id, user.id] })
    expect(Results::VerificationJob.jobs.map { |job| job.fetch("rls_user_id") }.uniq)
      .to eq([user.id])
  end

  it "never re-enqueues terminal failures that have no retry scheduled (including legacy rows)" do
    %w[unverified_error unverified_captcha unverified_degraded].each do |status|
      create_result(status, updated_at: 3.days.ago)
    end
    create_result("unverified_error", updated_at: 3.days.ago, next_verification_at: 2.hours.from_now)

    Results::StaleVerificationSweepJob.perform_async(user.id)
    perform_next_sidekiq_job(Results::StaleVerificationSweepJob, queue: "verifications")

    expect(Results::VerificationJob.jobs).to be_empty
  end

  it "leases what it enqueues so the next sweep does not enqueue it again" do
    pending_result = create_result("pending", updated_at: 31.minutes.ago)
    retry_result = create_result("unverified_error", updated_at: 3.days.ago, next_verification_at: 1.minute.ago)

    2.times do
      Results::StaleVerificationSweepJob.perform_async(user.id)
      perform_next_sidekiq_job(Results::StaleVerificationSweepJob, queue: "verifications")
    end

    expect(Results::VerificationJob.jobs.map { |job| job.fetch("args") })
      .to match_array([[pending_result.id, user.id], [retry_result.id, user.id]])
    expect(pending_result.reload.next_verification_at)
      .to be_within(1.minute).of(Time.current + Results::VerificationJob::CLAIM_LEASE)
  end

  it "does not let a block of old dead rows starve a stale pending result" do
    Results::StaleVerificationSweepJob::BATCH_SIZE.times do
      create_result("unverified_error", updated_at: 3.days.ago)
    end
    stale_pending = create_result("pending", updated_at: 40.minutes.ago)

    Results::StaleVerificationSweepJob.perform_async(user.id)
    perform_next_sidekiq_job(Results::StaleVerificationSweepJob, queue: "verifications")

    expect(Results::VerificationJob.jobs.map { |job| job.fetch("args") })
      .to eq([[stale_pending.id, user.id]])
  end

  private

  def create_result(status, updated_at:, next_verification_at: nil)
    result = create(:result, search: search, verification_status: status)
    result.update_columns(updated_at: updated_at, next_verification_at: next_verification_at)
    result
  end
end
