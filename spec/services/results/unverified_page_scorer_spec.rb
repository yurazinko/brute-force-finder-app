# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::UnverifiedPageScorer, type: :service do
  let(:result) do
    double(
      "result",
      url: "https://example.com/jobs/1",
      relevance_score: 90,
      matched_keywords: ["ruby"],
      verification_status: "pending"
    )
  end
  let(:keyword_groups) { [%w[ruby rails], %w[remote hybrid]] }
  let(:rank_result) do
    instance_double(
      Results::RelevanceRanker::RankResult,
      relevance_score: 100,
      matched_keywords: %w[rails remote],
      verification_status: "verified"
    )
  end

  describe ".call" do
    it "subtracts exactly 25 points from a non-capped strict-mode page score" do
      rank = instance_double(
        Results::RelevanceRanker::RankResult,
        relevance_score: 80,
        matched_keywords: %w[rails remote],
        verification_status: "verified"
      )
      allow(Results::RelevanceRanker).to receive(:call).and_return(rank)

      attributes = described_class.call(
        result,
        text: "main content",
        keyword_groups: keyword_groups,
        strict_mode: true
      )

      expect(attributes).to include(
        verification_status: "unverified_degraded",
        relevance_score: 55,
        matched_keywords: %w[rails remote]
      )
    end

    it "caps a perfect strict-mode fallback below the normal inbox threshold" do
      allow(Results::RelevanceRanker).to receive(:call).and_return(rank_result)

      attributes = described_class.call(
        result,
        text: "main content",
        keyword_groups: keyword_groups,
        strict_mode: true
      )

      expect(attributes[:relevance_score]).to eq(74)
    end

    it "returns a page-derived mismatch score rather than a network error" do
      partial_rank = instance_double(
        Results::RelevanceRanker::RankResult,
        relevance_score: 50,
        matched_keywords: ["rails"],
        verification_status: "mismatch"
      )
      allow(Results::RelevanceRanker).to receive(:call).and_return(partial_rank)

      attributes = described_class.call(
        result,
        text: "main content",
        keyword_groups: keyword_groups,
        strict_mode: true
      )

      expect(attributes).to include(verification_status: "mismatch", relevance_score: 50)
      expect(attributes[:matched_keywords]).to eq(["rails"])
    end

    it "caps balanced-mode degraded results at zero" do
      allow(Results::RelevanceRanker).to receive(:call).and_return(rank_result)

      attributes = described_class.call(
        result,
        text: "main content",
        keyword_groups: keyword_groups,
        strict_mode: false
      )

      expect(attributes[:relevance_score]).to eq(0)
    end

    it "does not inherit a title/URL score when extraction returns no content" do
      attributes = described_class.call(
        result,
        text: "",
        keyword_groups: keyword_groups,
        strict_mode: true
      )

      expect(attributes).to eq(
        verification_status: "unverified_degraded",
        relevance_score: 0,
        matched_keywords: []
      )
    end

    it "rejects excluded terms even when the page extraction is degraded" do
      attributes = described_class.call(
        result,
        text: "Ruby and Rails experience, but also mentions Django",
        keyword_groups: keyword_groups,
        strict_mode: true,
        excluded_terms: ["django"]
      )

      expect(attributes).to eq(
        verification_status: "mismatch",
        relevance_score: 0,
        matched_keywords: []
      )
    end

    it "does not apply the extraction penalty repeatedly to an already unverified result" do
      previously_unverified = double(
        "result",
        url: "https://example.com/jobs/1",
        relevance_score: 65,
        matched_keywords: ["ruby"],
        verification_status: "unverified_error"
      )

      attributes = described_class.call(
        previously_unverified,
        text: "",
        keyword_groups: keyword_groups,
        strict_mode: true
      )

      expect(attributes).to eq(
        verification_status: "unverified_degraded",
        relevance_score: 0,
        matched_keywords: []
      )
    end
  end
end
