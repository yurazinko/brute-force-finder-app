# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::VerificationJob, type: :job do
  include ActiveJob::TestHelper

  let(:search) { create(:search, query_conditions: "ruby rails", relevance_mode: "strict") }
  let(:result) do
    create(
      :result,
      search: search,
      url: "https://example.com/job/1",
      verification_status: "pending",
      matched_keywords: ["ruby"]
    )
  end

  let(:fetch_result) do
    instance_double(
      Results::PageFetcher::FetchResult,
      status: :verified,
      text: "full page text about ruby and rails development",
      captcha_detected?: false
    )
  end

  let(:rank_result) do
    instance_double(
      Results::RelevanceRanker::RankResult,
      relevance_score: 100,
      matched_keywords: ["rails"],
      verification_status: "verified"
    )
  end

  before do
    allow(Results::DomainThrottle).to receive(:reserve).and_return(0.0)
    allow(Results::StreamingPageFetcher).to receive(:fetch_and_match).and_return(fetch_result)
    allow(Results::RelevanceRanker).to receive(:call).and_return(rank_result)
    allow(SearchCampaigns::LifecycleNotifier).to receive(:broadcast_result_update)
  end

  describe ".enqueue_after_commit" do
    let(:user) { create(:user) }

    it "waits for the outer transaction to commit before enqueueing jobs" do
      commit_callback = nil
      allow(ActiveRecord).to receive(:after_all_transactions_commit) do |&block|
        commit_callback = block
      end
      expect(described_class).to receive(:perform_async).with(123, user.id).once

      described_class.enqueue_after_commit([123, 123, nil], user.id)

      expect(commit_callback).to be_a(Proc)
      commit_callback.call
    end

    it "does not register a callback when there are no result ids or tenant" do
      expect(ActiveRecord).not_to receive(:after_all_transactions_commit)

      described_class.enqueue_after_commit([], 1)
      described_class.enqueue_after_commit([123], nil)
    end
  end

  describe "#perform" do
    context "when result does not exist" do
      it "returns silently without raising errors" do
        expect { described_class.new.perform(-1) }.not_to(change { Result.count })
      end
    end

    context "when result is already verified" do
      before { result.update!(verification_status: "verified") }

      it "skips verification and exits early" do
        expect(Results::StreamingPageFetcher).not_to receive(:fetch_and_match)
        described_class.new.perform(result.id)
      end
    end

    context "when the domain's next fetch slot is in the future" do
      before do
        allow(Results::DomainThrottle).to receive(:reserve).with("example.com").and_return(4.5)
      end

      it "schedules itself once at the reserved slot instead of polling, and does not fetch yet" do
        expect(described_class).to receive(:perform_in).with(4.5, result.id, nil, 0, 1)
        expect(Results::StreamingPageFetcher).not_to receive(:fetch_and_match)

        described_class.new.perform(result.id)
      end

      it "extends the lease to cover the wait so the sweep cannot enqueue a duplicate" do
        allow(described_class).to receive(:perform_in)

        described_class.new.perform(result.id)

        expect(result.reload.next_verification_at)
          .to be_within(1.minute).of(4.5.seconds.from_now + described_class::CLAIM_LEASE)
      end

      it "does not reserve another slot when it runs at the slot it already holds" do
        expect(Results::DomainThrottle).not_to receive(:reserve)
        expect(Results::StreamingPageFetcher).to receive(:fetch_and_match).and_return(fetch_result)

        described_class.new.perform(result.id, nil, 0, 1)
      end
    end

    context "when page fetch is successful" do
      it "passes the owning search's relevance mode to the ranker" do
        expect(Results::RelevanceRanker).to receive(:call).with(
          result,
          fetch_result.text,
          [%w[ruby], %w[rails]],
          result.url,
          strict_mode: true,
          excluded_terms: []
        ).and_return(rank_result)

        described_class.new.perform(result.id)
      end

      it "replaces preview keywords with page keywords and marks the result verified" do
        described_class.new.perform(result.id)
        result.reload

        expect(result.verification_status).to eq("verified")
        expect(result.relevance_score).to eq(100)
        expect(result.matched_keywords).to eq(["rails"])
        expect(SearchCampaigns::LifecycleNotifier).to have_received(:broadcast_result_update).with(result)
      end

      it "reserves a per-domain Redis slot before fetching" do
        expect(Results::DomainThrottle).to receive(:reserve).with("example.com").and_return(0.0)

        described_class.new.perform(result.id)
      end
    end

    context "when extraction succeeds but the page does not match every query group" do
      it "does not mark the result verified from the search-engine preview" do
        result.update!(relevance_score: 80, matched_keywords: %w[ruby rails])
        partial_page_rank = instance_double(
          Results::RelevanceRanker::RankResult,
          relevance_score: 50,
          matched_keywords: ["ruby"],
          verification_status: "pending"
        )
        allow(Results::RelevanceRanker).to receive(:call).and_return(partial_page_rank)

        described_class.new.perform(result.id)
        result.reload

        expect(result.verification_status).to eq("mismatch")
        expect(result.relevance_score).to eq(50)
        expect(result.matched_keywords).to eq(["ruby"])
      end
    end

    context "when page extraction is degraded but semantic content was recovered" do
      let(:fetch_result) do
        instance_double(
          Results::PageFetcher::FetchResult,
          status: :degraded,
          text: "Main page content mentions rails and remote work.",
          captcha_detected?: false
        )
      end

      before do
        search.update!(query_conditions: "rails remote")
        allow(Results::DorkParser).to receive(:parse_groups).and_call_original
        allow(Results::RelevanceRanker).to receive(:call).and_call_original
      end

      it "keeps the result unverified, applies the 25-point penalty and caps it below the strict inbox threshold" do
        described_class.new.perform(result.id)
        result.reload

        expect(result.verification_status).to eq("unverified_degraded")
        expect(result.relevance_score).to eq(74)
        expect(result.matched_keywords).to contain_exactly("rails", "remote")
      end

      it "does not merge fallback keywords unless every keyword group matches in the recovered content" do
        partial_rank = instance_double(
          Results::RelevanceRanker::RankResult,
          relevance_score: 50,
          matched_keywords: ["rails"],
          verification_status: "mismatch"
        )
        allow(Results::RelevanceRanker).to receive(:call).and_return(partial_rank)
        result.relevance_score

        described_class.new.perform(result.id)
        result.reload

        expect(result.verification_status).to eq("mismatch")
        expect(result.relevance_score).to eq(50)
        expect(result.matched_keywords).to eq(["rails"])
      end
    end

    context "when main-content extraction completely fails" do
      let(:fetch_result) do
        instance_double(
          Results::PageFetcher::FetchResult,
          status: :extraction_failed,
          text: "",
          captcha_detected?: false
        )
      end

      it "marks the result unverified and applies the fallback penalty without inventing matches" do
        result.relevance_score

        described_class.new.perform(result.id)
        result.reload

        expect(result.verification_status).to eq("unverified_degraded")
        expect(result.relevance_score).to eq(0)
        expect(result.matched_keywords).to be_empty
      end
    end

    context "when page fetch encounters a CAPTCHA" do
      let(:fetch_result) do
        instance_double(
          Results::PageFetcher::FetchResult,
          status: :captcha,
          text: "",
          retry_after: nil,
          captcha_detected?: true
        )
      end

      it "marks the result unverified, removes preview matches and applies the CAPTCHA floor for a candidate" do
        described_class.new.perform(result.id, nil, described_class::MAX_FETCH_ATTEMPTS)
        result.reload

        expect(result.verification_status).to eq("unverified_captcha")
        expect(result.relevance_score).to eq(Results::RelevanceRanker::CAPTCHA_SCORE_FLOOR)
        expect(result.matched_keywords).to be_empty
      end

      it "does not boost a result when the primary group did not match" do
        result.update!(matched_keywords: ["rails"], relevance_score: 0)

        described_class.new.perform(result.id, nil, described_class::MAX_FETCH_ATTEMPTS)

        expect(result.reload.relevance_score).to eq(0)
        expect(result.reload.matched_keywords).to be_empty
      end

      it "does not let a primary-only CAPTCHA candidate bypass balanced mode's secondary-group requirement" do
        search.update!(relevance_mode: "balanced")
        result.update!(matched_keywords: ["ruby"], relevance_score: 0)

        described_class.new.perform(result.id, nil, described_class::MAX_FETCH_ATTEMPTS)

        expect(result.reload.relevance_score).to eq(0)
        expect(result.reload.matched_keywords).to be_empty
      end

      it "keeps a balanced CAPTCHA candidate above the floor when primary and a later group matched" do
        search.update!(relevance_mode: "balanced")
        result.update!(matched_keywords: %w[ruby rails], relevance_score: 10)

        described_class.new.perform(result.id, nil, described_class::MAX_FETCH_ATTEMPTS)

        expect(result.reload.relevance_score).to eq(Results::RelevanceRanker::CAPTCHA_SCORE_FLOOR)
        expect(result.reload.matched_keywords).to be_empty
      end
    end

    context "when page fetch encounters a network or generic error" do
      let(:fetch_result) do
        instance_double(
          Results::PageFetcher::FetchResult,
          status: :error,
          text: "",
          retry_after: nil,
          captcha_detected?: false
        )
      end

      it "penalizes an unverified preview candidate and removes its provisional matches" do
        result.relevance_score
        described_class.new.perform(result.id, nil, described_class::MAX_FETCH_ATTEMPTS)
        result.reload

        expect(result.verification_status).to eq("unverified_error")
        expect(result.relevance_score).to eq(0)
        expect(result.matched_keywords).to be_empty
      end
    end
  end

  describe "retry budget and scheduling" do
    def stub_fetch(status:, status_code: nil, permanent: false, retry_after: nil)
      failed = instance_double(
        Results::PageFetcher::FetchResult,
        status: status,
        text: "",
        status_code: status_code,
        retry_after: retry_after,
        captcha_detected?: status == :captcha,
        permanent?: permanent
      )
      allow(Results::StreamingPageFetcher).to receive(:fetch_and_match).and_return(failed)
    end

    it "retries a transient failure through the in-job chain without touching the sweep budget" do
      stub_fetch(status: :error)

      expect(described_class).to receive(:perform_in).with(30.seconds, result.id, nil, 1)
      described_class.new.perform(result.id)

      expect(result.reload.verification_attempts).to eq(0)
    end

    it "honours Retry-After when the server asks for a longer cooldown" do
      stub_fetch(status: :error, status_code: 429, retry_after: 300)

      expect(described_class).to receive(:perform_in).with(5.minutes, result.id, nil, 1)
      described_class.new.perform(result.id)

      expect(result.reload.verification_attempts).to eq(0)
    end

    it "schedules one sweep retry when the in-job chain is exhausted" do
      stub_fetch(status: :error)

      described_class.new.perform(result.id, nil, described_class::MAX_FETCH_ATTEMPTS)
      result.reload

      expect(result.verification_status).to eq("unverified_error")
      expect(result.verification_attempts).to eq(1)
      expect(result.next_verification_at).to be_within(1.minute).of(1.hour.from_now)
    end

    it "gives up (no further schedule) once the sweep retry budget is spent" do
      stub_fetch(status: :error)
      result.update!(verification_attempts: described_class::SWEEP_BACKOFFS.size)

      described_class.new.perform(result.id, nil, described_class::MAX_FETCH_ATTEMPTS)
      result.reload

      expect(result.verification_attempts).to eq(described_class::SWEEP_BACKOFFS.size + 1)
      expect(result.next_verification_at).to be_nil
    end

    it "records a plain HTTP 403 as an error rather than a CAPTCHA" do
      result.update!(matched_keywords: ["ruby"], relevance_score: 50)
      stub_fetch(status: :error, status_code: 403)

      described_class.new.perform(result.id, nil, described_class::MAX_FETCH_ATTEMPTS)
      result.reload

      expect(result.verification_status).to eq("unverified_error")
      expect(result.relevance_score).to eq(0)
      expect(result.matched_keywords).to be_empty
    end

    it "keeps the sweep retry behind Retry-After when the server asks for a longer cooldown" do
      stub_fetch(status: :error, status_code: 429, retry_after: 7_200)

      described_class.new.perform(result.id, nil, described_class::MAX_FETCH_ATTEMPTS)
      result.reload

      expect(result.next_verification_at).to be_within(5.seconds).of(2.hours.from_now)
    end

    it "does not retry or reschedule permanent failures such as 404" do
      stub_fetch(status: :error, status_code: 404, permanent: true)

      expect(described_class).not_to receive(:perform_in)
      described_class.new.perform(result.id)
      result.reload

      expect(result.verification_status).to eq("unverified_error")
      expect(result.verification_attempts).to eq(0)
      expect(result.next_verification_at).to be_nil
    end

    it "clears the lease when the result reaches a definitive verdict" do
      result.update!(next_verification_at: 10.minutes.from_now)

      described_class.new.perform(result.id)
      result.reload

      expect(result.verification_status).to eq("verified")
      expect(result.next_verification_at).to be_nil
    end
  end
end
