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
    it "subtracts exactly 25 points from a non-capped strict-mode score" do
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
        verification_status: "unverified_error",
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

    it "keeps only partial matches from recovered page content and subtracts 25 from the existing score" do
      partial_rank = instance_double(
        Results::RelevanceRanker::RankResult,
        relevance_score: 50,
        matched_keywords: ["rails"],
        verification_status: "pending"
      )
      allow(Results::RelevanceRanker).to receive(:call).and_return(partial_rank)

      attributes = described_class.call(
        result,
        text: "main content",
        keyword_groups: keyword_groups,
        strict_mode: true
      )

      expect(attributes).to include(verification_status: "unverified_error", relevance_score: 65)
      expect(attributes[:matched_keywords]).to eq(["rails"])
    end

    it "caps balanced-mode degraded results at zero so they remain in the less-relevant feed" do
      allow(Results::RelevanceRanker).to receive(:call).and_return(rank_result)

      attributes = described_class.call(
        result,
        text: "main content",
        keyword_groups: keyword_groups,
        strict_mode: false
      )

      expect(attributes[:relevance_score]).to eq(0)
    end

    it "applies the penalty even when neither the gem nor semantic fallback can extract content" do
      expect(Results::RelevanceRanker).not_to receive(:call)

      attributes = described_class.call(
        result,
        text: "",
        keyword_groups: keyword_groups,
        strict_mode: true
      )

      expect(attributes).to eq(
        verification_status: "unverified_error",
        relevance_score: 65,
        matched_keywords: []
      )
    end

    it "keeps a balanced-mode result at zero when page extraction returned no content" do
      balanced_result = double(
        "result",
        url: "https://example.com/jobs/1",
        relevance_score: 0,
        matched_keywords: ["ruby"],
        verification_status: "pending"
      )

      attributes = described_class.call(
        balanced_result,
        text: "",
        keyword_groups: keyword_groups,
        strict_mode: false
      )

      expect(attributes).to eq(
        verification_status: "unverified_error",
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
        verification_status: "unverified_error",
        relevance_score: 65,
        matched_keywords: []
      )
    end
  end
end
