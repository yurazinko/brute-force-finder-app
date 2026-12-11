# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::BatchPersister, type: :service do
  let(:user) { create(:user) }
  let(:search) { create(:search, user: user) }
  let(:prompt) { create(:prompt, search: search) }
  let!(:verified_result) do
    create(
      :result,
      search: search,
      url: "https://example.com/job/verified",
      verification_status: "verified",
      relevance_score: 93,
      matched_keywords: %w[ruby rails]
    )
  end

  it "does not downgrade a verified result when a repeated scrape is only pending" do
    incoming = [{
      search_id: search.id,
      url: verified_result.url,
      url_hash: verified_result.url_hash,
      title: "Updated title",
      content: "Partial snippet",
      engine: "SearXNG",
      relevance_score: 25,
      verification_status: "pending",
      matched_keywords: ["ruby"]
    }]

    described_class.call(search, prompt, incoming)

    expect(verified_result.reload).to have_attributes(
      verification_status: "verified",
      relevance_score: 93,
      matched_keywords: %w[ruby rails],
      title: "Updated title"
    )
  end
  context "when an earlier page verification was inconclusive" do
    let!(:unverified_result) do
      create(
        :result,
        search: search,
        url: "https://example.com/product/1",
        verification_status: "unverified_error",
        relevance_score: 49,
        matched_keywords: ["product"]
      )
    end

    it "does not replace recovered page matches or the penalty with preview matches" do
      incoming = [{
        url: unverified_result.url,
        url_hash: unverified_result.url_hash,
        title: "Updated product title",
        content: "A noisy search preview containing footer keywords",
        engine: "SearXNG",
        relevance_score: 100,
        verification_status: "pending",
        matched_keywords: %w[footer sidebar]
      }]

      described_class.call(search, prompt, incoming)

      expect(unverified_result.reload).to have_attributes(
        verification_status: "unverified_error",
        relevance_score: 49,
        matched_keywords: ["product"],
        title: "Updated product title"
      )
    end
  end

end

RSpec.describe Results::BatchPersister, type: :service do
  describe "verification job scheduling" do
    let(:user) { create(:user) }
    let(:search) { create(:search, user: user) }
    let(:prompt) { create(:prompt, search: search) }
    let!(:pending_result) do
      create(
        :result, search: search, url: "https://example.com/job/pending",
                 verification_status: "pending"
      )
    end

    it "does not return an already pending result as a new verification candidate on every scrape" do
      incoming = [{
        url: pending_result.url, url_hash: pending_result.url_hash,
        title: "Updated title", content: "Updated snippet", engine: "SearXNG",
        verification_status: "pending", relevance_score: 0
      }]

      metrics = described_class.call(search, prompt, incoming)

      expect(metrics[:verification_result_ids]).to be_empty
      expect(metrics[:new_results]).to be_empty
    end
  end
end
