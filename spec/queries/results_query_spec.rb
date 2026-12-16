# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::Query, type: :query do
  let(:user) { create(:user) }

  context "Scenario 1: When campaign is in BALANCED mode" do
    let(:search) { create(:search, user: user, show_acknowledged: false, relevance_mode: "balanced") }

    let!(:unread_relevant) do
      create(:result, search: search, status: "unread", acknowledged: false, relevance_score: 10, verification_status: "verified", title: "Ruby")
    end
    let!(:unread_acknowledged) do
      create(:result, search: search, status: "unread", acknowledged: true, relevance_score: 20, verification_status: "verified", title: "Rails")
    end
    let!(:watched_relevant) do
      create(:result, search: search, status: "watched", acknowledged: true, relevance_score: 30, verification_status: "verified", title: "Watched")
    end
    let!(:unread_irrelevant) do
      create(:result, search: search, status: "unread", acknowledged: false, relevance_score: 0, title: "Noise")
    end

    it "returns relevant unread results (> 0) by default and respects the search acknowledgement setting" do
      results = described_class.call(search.results, {}, search: search)

      expect(results).to contain_exactly(unread_relevant)
    end

    it "includes acknowledged unread results when explicitly requested" do
      results = described_class.call(
        search.results,
        { show_acknowledged: "true" },
        search: search
      )

      expect(results).to contain_exactly(unread_acknowledged, unread_relevant)
    end

    it "switches the result status filter away from inbox" do
      results = described_class.call(
        search.results,
        { status: "watched", show_less_relevant: "true" },
        search: search
      )

      expect(results).to contain_exactly(watched_relevant)
    end

    it "returns less relevant results (<= 0) when requested" do
      results = described_class.call(
        search.results,
        { show_less_relevant: "true" },
        search: search
      )

      expect(results).to contain_exactly(unread_irrelevant)
    end

    it "applies keyword filtering before pagination" do
      results = described_class.call(
        search.results,
        { keyword: "Rails", show_acknowledged: "true" },
        search: search
      )

      expect(results).to contain_exactly(unread_acknowledged)
    end
  end

  context "Scenario 2: When campaign is in STRICT mode" do
    let(:search) { create(:search, user: user, show_acknowledged: false, relevance_mode: "strict") }

    let!(:fully_relevant) do
      create(
        :result,
        search: search,
        status: "unread",
        acknowledged: false,
        relevance_score: 100,
        verification_status: "verified",
        title: "Perfect Match"
      )
    end
    let!(:partial_relevant) do
      create(
        :result,
        search: search,
        status: "unread",
        acknowledged: false,
        relevance_score: 50,
        verification_status: "verified",
        title: "Partial Match"
      )
    end
    let!(:near_full_partial) do
      create(
        :result,
        search: search,
        status: "unread",
        acknowledged: false,
        relevance_score: 74,
        verification_status: "verified",
        title: "Almost Full Match"
      )
    end
    let!(:irrelevant) do
      create(:result, search: search, status: "unread", acknowledged: false, relevance_score: 0, title: "No Match")
    end

    let!(:threshold_match) do
      create(
        :result,
        search: search,
        status: "unread",
        acknowledged: false,
        relevance_score: 75,
        verification_status: "verified",
        title: "Threshold Match"
      )
    end

    it "returns only verified results meeting the shared threshold (>= 75) by default" do
      results = described_class.call(search.results, {}, search: search)

      expect(results).to contain_exactly(fully_relevant, threshold_match)
    end

    it "returns verified scores below 75 and noise when show_less_relevant is requested" do
      results = described_class.call(
        search.results,
        { show_less_relevant: "true" },
        search: search
      )

      expect(results).to contain_exactly(partial_relevant, near_full_partial, irrelevant)
    end
  end

  context "when page extraction remains unverified" do
    let(:strict_search) { create(:search, user: user, relevance_mode: "strict") }
    let(:balanced_search) { create(:search, user: user, relevance_mode: "balanced") }
    let!(:strict_unverified) do
      create(
        :result,
        search: strict_search,
        status: "unread",
        acknowledged: false,
        relevance_score: 74,
        verification_status: "unverified_error"
      )
    end
    let!(:balanced_unverified) do
      create(
        :result,
        search: balanced_search,
        status: "unread",
        acknowledged: false,
        relevance_score: 0,
        verification_status: "unverified_error"
      )
    end

    it "keeps strict-mode fallback results out of the normal inbox" do
      results = described_class.call(strict_search.results, {}, search: strict_search)

      expect(results).to be_empty
    end

    it "keeps strict-mode fallback results available in the less-relevant feed" do
      results = described_class.call(
        strict_search.results,
        { show_less_relevant: "true" },
        search: strict_search
      )

      expect(results).to contain_exactly(strict_unverified)
    end

    it "keeps balanced-mode fallback results at the zero-score boundary" do
      normal_results = described_class.call(balanced_search.results, {}, search: balanced_search)
      less_relevant_results = described_class.call(
        balanced_search.results,
        { show_less_relevant: "true" },
        search: balanced_search
      )

      expect(normal_results).to be_empty
      expect(less_relevant_results).to contain_exactly(balanced_unverified)
    end
  end

  context "when the global feed contains searches with different relevance modes" do
    let(:balanced_search) { create(:search, user: user, relevance_mode: "balanced") }
    let(:strict_search) { create(:search, user: user, relevance_mode: "strict") }

    let!(:balanced_match) do
      create(:result, search: balanced_search, status: "unread", relevance_score: 50, verification_status: "verified")
    end
    let!(:balanced_primary_only) { create(:result, search: balanced_search, status: "unread", relevance_score: 0) }
    let!(:strict_full_match) do
      create(:result, search: strict_search, status: "unread", relevance_score: 100, verification_status: "verified")
    end
    let!(:strict_partial_match) do
      create(:result, search: strict_search, status: "unread", relevance_score: 50, verification_status: "verified")
    end

    it "applies each result's parent search threshold in the normal feed" do
      results = described_class.call(Result.where(search_id: [balanced_search.id, strict_search.id]), {})

      expect(results).to contain_exactly(balanced_match, strict_full_match)
    end

    it "applies the matching inverse threshold when less relevant results are requested" do
      results = described_class.call(
        Result.where(search_id: [balanced_search.id, strict_search.id]),
        { show_less_relevant: "true" }
      )

      expect(results).to contain_exactly(balanced_primary_only, strict_partial_match)
    end
  end
end
