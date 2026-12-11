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
    allow(Results::DorkParser).to receive(:parse_groups).and_return([%w[ruby], %w[rails]])
    allow(Results::StreamingPageFetcher).to receive(:fetch_and_match).and_return(fetch_result)
    allow(Results::RelevanceRanker).to receive(:call).and_return(rank_result)
    allow(Rails.cache).to receive(:write).and_return(true)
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

    context "when domain is throttled" do
      before do
        allow(Rails.cache).to receive(:write)
          .with("domain_throttle:example.com", true, nx: true, expires_in: 3.seconds)
          .and_return(false)
      end

      it "reschedules the job using perform_in with jitter and does not fetch the page" do
        expect(described_class).to receive(:perform_in).with(be_between(3.seconds, 6.seconds), result.id)
        expect(Results::StreamingPageFetcher).not_to receive(:fetch_and_match)

        described_class.new.perform(result.id)
      end
    end

    context "when page fetch is successful" do
      it "passes the owning search's relevance mode to the ranker" do
        expect(Results::RelevanceRanker).to receive(:call).with(
          result,
          fetch_result.text,
          [%w[ruby], %w[rails]],
          result.url,
          strict_mode: true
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

      it "attempts to acquire domain throttle lock atomically at the start" do
        expect(Rails.cache).to receive(:write)
          .with("domain_throttle:example.com", true, nx: true, expires_in: 3.seconds)
          .and_call_original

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

        expect(result.verification_status).to eq("unverified_error")
        expect(result.relevance_score).to eq(55)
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

        expect(result.verification_status).to eq("unverified_error")
        expect(result.relevance_score).to eq(74)
        expect(result.matched_keywords).to contain_exactly("rails", "remote")
      end

      it "does not merge fallback keywords unless every keyword group matches in the recovered content" do
        partial_rank = instance_double(
          Results::RelevanceRanker::RankResult,
          relevance_score: 50,
          matched_keywords: ["rails"],
          verification_status: "pending"
        )
        allow(Results::RelevanceRanker).to receive(:call).and_return(partial_rank)
        original_score = result.relevance_score

        described_class.new.perform(result.id)
        result.reload

        expect(result.verification_status).to eq("unverified_error")
        expect(result.relevance_score).to eq([original_score - 25, 74].min)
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
        original_score = result.relevance_score

        described_class.new.perform(result.id)
        result.reload

        expect(result.verification_status).to eq("unverified_error")
        expect(result.relevance_score).to eq([original_score - 25, 74].min)
        expect(result.matched_keywords).to be_empty
      end
    end

    context "when page fetch encounters a CAPTCHA" do
      let(:fetch_result) do
        instance_double(
          Results::PageFetcher::FetchResult,
          status: :error,
          text: "",
          captcha_detected?: true
        )
      end

      it "marks the result unverified, removes preview matches and applies the CAPTCHA floor for a candidate" do
        described_class.new.perform(result.id)
        result.reload

        expect(result.verification_status).to eq("unverified_captcha")
        expect(result.relevance_score).to eq(Results::RelevanceRanker::CAPTCHA_SCORE_FLOOR)
        expect(result.matched_keywords).to be_empty
      end

      it "does not boost a result when the primary group did not match" do
        result.update!(matched_keywords: ["rails"], relevance_score: -100)

        described_class.new.perform(result.id)

        expect(result.reload.relevance_score).to eq(-125)
        expect(result.reload.matched_keywords).to be_empty
      end

      it "does not let a primary-only CAPTCHA candidate bypass balanced mode's secondary-group requirement" do
        search.update!(relevance_mode: "balanced")
        result.update!(matched_keywords: ["ruby"], relevance_score: 0)

        described_class.new.perform(result.id)

        expect(result.reload.relevance_score).to eq(0)
        expect(result.reload.matched_keywords).to be_empty
      end

      it "keeps a balanced CAPTCHA candidate above the floor when primary and a later group matched" do
        search.update!(relevance_mode: "balanced")
        result.update!(matched_keywords: %w[ruby rails], relevance_score: 10)

        described_class.new.perform(result.id)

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
          captcha_detected?: false
        )
      end

      it "penalizes an unverified preview candidate and removes its provisional matches" do
        original_score = result.relevance_score
        described_class.new.perform(result.id)
        result.reload

        expect(result.verification_status).to eq("unverified_error")
        expect(result.relevance_score).to eq([original_score - 25, 74].min)
        expect(result.matched_keywords).to be_empty
      end
    end
  end
end
