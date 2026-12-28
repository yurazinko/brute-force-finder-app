# frozen_string_literal: true

require "rails_helper"
require "sidekiq/testing"
require_relative "../support/system_test_helpers"

RSpec.describe QuickSearches::ResultVerificationJob, type: :job do
  let(:token) { SecureRandom.hex(16) }
  let(:user_id) { nil }
  let(:query) { '"Ruby" "developer"' }
  let(:state) do
    {
      "token" => token,
      "user_id" => user_id,
      "query" => query,
      "verification_total_count" => 1,
      "verification_completed_count" => 0
    }
  end
  let(:attributes) do
    {
      "url" => "https://example.com/job/1",
      "url_hash" => "result-hash",
      "title" => "Ruby developer",
      "content" => "Ruby developer role",
      "engine" => "SearXNG",
      "status" => "unread",
      "relevance_score" => 50,
      "matched_keywords" => %w[Ruby],
      "verification_status" => "pending"
    }
  end

  before do
    allow(Results::DomainThrottle).to receive(:acquire?).and_return(true)
    allow(QuickSearch::Store).to receive_messages(
      fetch: state,
      result: attributes,
      update_result!: attributes.merge("verification_status" => "unverified_captcha"),
      complete_verification!: state.merge("status" => "completed")
    )
    allow(QuickSearch::Store).to receive(:update!).and_return(state)
    allow(QuickSearch::Broadcaster).to receive(:status)
    allow(QuickSearch::Broadcaster).to receive(:replace_result)
    allow(Results::StreamingPageFetcher).to receive(:fetch_and_match)
      .and_return(Results::PageFetcher::FetchResult.new(text: "", status: :captcha))
  end

  it "marks CAPTCHA results without trying to solve them and broadcasts the updated card" do
    described_class.new.perform(
      token, user_id, attributes.fetch("url_hash"), Results::VerificationJob::MAX_FETCH_ATTEMPTS
    )

    expect(QuickSearch::Store).to have_received(:update_result!).with(
      token,
      url_hash: "result-hash",
      attributes: hash_including(
        verification_status: "unverified_captcha",
        relevance_score: 25,
        matched_keywords: []
      )
    )
    expect(QuickSearch::Broadcaster).to have_received(:replace_result).with(token, an_instance_of(Result))
    expect(QuickSearch::Store).to have_received(:complete_verification!).with(token, url_hash: "result-hash")
  end
end

RSpec.describe QuickSearches::ResultVerificationJob, type: :job do
  context "when page extraction is degraded" do
    let(:token) { SecureRandom.hex(16) }
    let(:user_id) { nil }
    let(:query) { '"Ruby" "developer"' }
    let(:state) do
      {
        "token" => token,
        "user_id" => user_id,
        "query" => query,
        "verification_total_count" => 1,
        "verification_completed_count" => 0
      }
    end
    let(:attributes) do
      {
        "url" => "https://example.com/job/1",
        "url_hash" => "degraded-result-hash",
        "title" => "Ruby developer",
        "content" => "Ruby developer role",
        "engine" => "SearXNG",
        "status" => "unread",
        "relevance_score" => 50,
        "matched_keywords" => ["Ruby"],
        "verification_status" => "pending"
      }
    end

    before do
      allow(Results::DomainThrottle).to receive(:acquire?).and_return(true)
      allow(QuickSearch::Store).to receive_messages(
        fetch: state,
        result: attributes,
        update_result!: attributes.merge("verification_status" => "unverified_error"),
        complete_verification!: state.merge("status" => "completed")
      )
      allow(QuickSearch::Store).to receive(:update!).and_return(state)
      allow(QuickSearch::Broadcaster).to receive(:status)
      allow(QuickSearch::Broadcaster).to receive(:replace_result)
      allow(Results::DorkParser).to receive(:parse_groups).and_return([%w[ruby], %w[developer]])
      allow(Results::StreamingPageFetcher).to receive(:fetch_and_match).and_return(
        Results::PageFetcher::FetchResult.new(
          text: "Ruby developer main content from the recovered job description",
          status: :degraded,
          extraction_source: :semantic_fallback
        )
      )
      allow(Results::RelevanceRanker).to receive(:call).and_return(
        Results::RelevanceRanker::RankResult.new(
          relevance_score: 100,
          matched_keywords: %w[ruby developer],
          verification_status: "verified",
          valid?: true
        )
      )
    end

    it "marks the result unverified, applies the penalty and caps it below the strict inbox threshold" do
      described_class.new.perform(token, user_id, attributes.fetch("url_hash"))

      expect(QuickSearch::Store).to have_received(:update_result!).with(
        token,
        url_hash: "degraded-result-hash",
        attributes: hash_including(
          verification_status: "unverified_degraded",
          relevance_score: 74,
          matched_keywords: %w[ruby developer]
        )
      )
    end
  end
end

RSpec.describe QuickSearches::ResultVerificationJob, type: :job do
  let(:token) { SecureRandom.hex(16) }
  let(:user_id) { nil }
  let(:query) { '"Ruby" "developer"' }
  let(:state) do
    {
      "token" => token,
      "user_id" => user_id,
      "query" => query,
      "verification_total_count" => 1,
      "verification_completed_count" => 0
    }
  end
  let(:attributes) do
    {
      "url" => "https://example.com/article/1",
      "url_hash" => "page-match-result-hash",
      "title" => "Ruby developer",
      "content" => "Ruby appears only in the search preview",
      "engine" => "SearXNG",
      "status" => "unread",
      "relevance_score" => 90,
      "matched_keywords" => %w[Ruby developer sidebar],
      "verification_status" => "pending"
    }
  end

  before do
    allow(Results::DomainThrottle).to receive(:acquire?).and_return(true)
    allow(QuickSearch::Store).to receive_messages(
      fetch: state,
      result: attributes,
      update_result!: attributes,
      complete_verification!: state.merge("status" => "completed")
    )
    allow(QuickSearch::Store).to receive(:update!).and_return(state)
    allow(QuickSearch::Broadcaster).to receive(:status)
    allow(QuickSearch::Broadcaster).to receive(:replace_result)
    allow(Results::DorkParser).to receive(:parse_groups).and_return([%w[ruby], %w[developer]])
  end

  it "marks verified only when all query groups match the extracted page and stores page-only keywords" do
    allow(Results::StreamingPageFetcher).to receive(:fetch_and_match).and_return(
      Results::PageFetcher::FetchResult.new(
        text: "A real page about Ruby developer tooling",
        status: :verified
      )
    )
    allow(Results::RelevanceRanker).to receive(:call).and_return(
      Results::RelevanceRanker::RankResult.new(
        relevance_score: 100,
        matched_keywords: %w[ruby developer],
        verification_status: "verified",
        valid?: true
      )
    )

    described_class.new.perform(token, user_id, attributes.fetch("url_hash"))

    expect(QuickSearch::Store).to have_received(:update_result!).with(
      token,
      url_hash: "page-match-result-hash",
      attributes: hash_including(
        verification_status: "verified",
        relevance_score: 100,
        matched_keywords: %w[ruby developer]
      )
    )
  end

  it "does not let complete preview matches verify a page missing one query group" do
    allow(Results::StreamingPageFetcher).to receive(:fetch_and_match).and_return(
      Results::PageFetcher::FetchResult.new(
        text: "The page discusses Ruby but not the required developer topic",
        status: :verified
      )
    )
    allow(Results::RelevanceRanker).to receive(:call).and_return(
      Results::RelevanceRanker::RankResult.new(
        relevance_score: 50,
        matched_keywords: ["ruby"],
        verification_status: "pending",
        valid?: true
      )
    )

    described_class.new.perform(token, user_id, attributes.fetch("url_hash"))

    expect(QuickSearch::Store).to have_received(:update_result!).with(
      token,
      url_hash: "page-match-result-hash",
      attributes: hash_including(
        verification_status: "mismatch",
        relevance_score: 50,
        matched_keywords: ["ruby"]
      )
    )
  end

  it "clears preview keywords and applies the unverified penalty when page fetching fails" do
    allow(Results::StreamingPageFetcher).to receive(:fetch_and_match).and_return(
      Results::PageFetcher::FetchResult.new(text: "", status: :error)
    )

    described_class.new.perform(
      token, user_id, attributes.fetch("url_hash"), Results::VerificationJob::MAX_FETCH_ATTEMPTS
    )

    expect(QuickSearch::Store).to have_received(:update_result!).with(
      token,
      url_hash: "page-match-result-hash",
      attributes: hash_including(
        verification_status: "unverified_error",
        relevance_score: 0,
        matched_keywords: []
      )
    )
  end
end

RSpec.describe QuickSearches::ResultVerificationJob, type: :job do
  let(:token) { SecureRandom.hex(16) }
  let(:url_hash) { "integration-#{SecureRandom.hex(8)}" }
  let(:result_url) { "https://quick-search-#{SecureRandom.hex(5)}.example.test/jobs/ruby" }

  before do
    Sidekiq::Testing.fake!
    described_class.jobs.clear
    seed_pending_result
  end

  after do
    QuickSearch::Store.clear!(token)
    clear_domain_throttle
    described_class.jobs.clear
  end

  it "retries transient HTTP failures and only completes after the retry budget is exhausted" do
    stub_request(:get, result_url).to_return(status: 503)
    enqueue_verification

    (0..Results::VerificationJob::MAX_FETCH_ATTEMPTS).each do |attempt|
      payload = perform_next_sidekiq_job(described_class, queue: "verifications")
      expect(payload.fetch("args").fetch(3, 0)).to eq(attempt)

      next unless attempt < Results::VerificationJob::MAX_FETCH_ATTEMPTS

      expect(QuickSearch::Store.result(token, url_hash: url_hash))
        .to include("verification_status" => "pending")
      expect(described_class.jobs.last.fetch("args").last).to eq(attempt + 1)
      clear_domain_throttle
    end

    expect(QuickSearch::Store.result(token, url_hash: url_hash)).to include(
      "verification_status" => "unverified_error",
      "relevance_score" => 0,
      "matched_keywords" => []
    )
    expect(QuickSearch::Store.fetch(token)).to include(
      "status" => "completed",
      "verification_completed_count" => 1,
      "verification_pending_count" => 0
    )
    expect(stub_request(:get, result_url)).to have_been_requested.times(
      Results::VerificationJob::MAX_FETCH_ATTEMPTS + 1
    )
  end

  it "reschedules a throttled domain without fetching and proceeds after the throttle expires" do
    allow(Results::StreamingPageFetcher).to receive(:fetch_and_match).and_return(
      Results::PageFetcher::FetchResult.new(
        text: "Ruby developer role. Build and maintain Ruby applications with a distributed backend " \
              "engineering team. Own production services, deployment and operational tooling.",
        status: :verified
      )
    )
    expect(Results::DomainThrottle.acquire?(URI(result_url).host)).to be(true)
    enqueue_verification

    first_payload = perform_next_sidekiq_job(described_class, queue: "verifications")

    expect(first_payload.fetch("args").fetch(3, 0)).to eq(0)
    expect(described_class.jobs.last.fetch("args").last).to eq(0)
    expect(QuickSearch::Store.result(token, url_hash: url_hash))
      .to include("verification_status" => "pending")
    expect(Results::StreamingPageFetcher).not_to have_received(:fetch_and_match)

    clear_domain_throttle
    perform_next_sidekiq_job(described_class, queue: "verifications")

    expect(QuickSearch::Store.result(token, url_hash: url_hash))
      .to include("verification_status" => "verified")
    expect(QuickSearch::Store.fetch(token)).to include("status" => "completed")
    expect(Results::StreamingPageFetcher).to have_received(:fetch_and_match).once
  end

  it "honours Retry-After when rescheduling a rate-limited page" do
    allow(Results::DomainThrottle).to receive(:acquire?).and_return(true)
    stub_request(:get, result_url).to_return(
      status: 429,
      headers: { "Retry-After" => "120" },
      body: "Too many requests"
    )
    enqueue_verification

    started_at = Time.current
    perform_next_sidekiq_job(described_class, queue: "verifications")

    scheduled_job = described_class.jobs.find { |job| job.fetch("args").fetch(3, 0) == 1 }
    expect(scheduled_job).to be_present
    expect(scheduled_job.fetch("at")).to be_within(5.seconds).of((started_at + 120.seconds).to_f)
    expect(QuickSearch::Store.result(token, url_hash: url_hash))
      .to include("verification_status" => "pending")
  end

  it "marks the result as an error when the shared verifier raises unexpectedly" do
    allow(Results::PageVerifier).to receive(:call).and_raise(IOError, "unexpected verifier failure")
    enqueue_verification

    perform_next_sidekiq_job(described_class, queue: "verifications")

    expect(QuickSearch::Store.result(token, url_hash: url_hash)).to include(
      "verification_status" => "unverified_error",
      "relevance_score" => 0,
      "matched_keywords" => []
    )
    expect(QuickSearch::Store.fetch(token)).to include("status" => "completed")
  end

  private

  def seed_pending_result
    QuickSearch::Store.create!(token: token, user_id: nil, query: '"Ruby" "developer"')
    QuickSearch::Store.append_results(token, [pending_result_attributes])
    QuickSearch::Store.begin_verifications!(token, 1)
  end

  def pending_result_attributes
    {
      url: result_url, url_hash: url_hash, title: "Ruby developer role",
      content: "Ruby developer role preview", engine: "Integration test",
      status: "unread", acknowledged: false, relevance_score: 0,
      matched_keywords: [], verification_status: "pending", created_at: Time.current.iso8601
    }
  end

  def enqueue_verification
    described_class.perform_async(token, nil, url_hash)
  end

  def clear_domain_throttle
    Sidekiq.redis { |redis| redis.del("domain_throttle:#{URI(result_url).host}") }
  end
end
