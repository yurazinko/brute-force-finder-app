# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::PageVerifier, type: :service do
  let(:query) { '(ruby OR "ruby on rails") poland' }
  let(:search) { create(:search, query_conditions: query) }
  let(:result) { create(:result, search: search) }
  let(:page_text) { "Ruby on Rails engineer based in Poland" }
  let(:fetch_result) do
    Results::PageFetcher::FetchResult.new(text: page_text, status: :verified)
  end

  subject(:outcome) { described_class.call(result, search: search) }

  before do
    allow(Results::StreamingPageFetcher).to receive(:fetch_and_match)
      .with(result.url, keyword_groups: Results::DorkParser.parse(query).groups)
      .and_return(fetch_result)
  end

  describe "quoted phrase alternatives" do
    it "preserves the phrase as the matched keyword when a shorter alternative also appears" do
      expect(outcome.attributes).to include(
        verification_status: "verified",
        relevance_score: 100,
        matched_keywords: ["ruby on rails", "poland"]
      )
    end

    context "when the quoted phrase is the only allowed alternative" do
      let(:query) { '"ruby on rails" poland' }
      let(:page_text) { "Ruby developer based in Poland" }

      it "does not treat a component word as a phrase match" do
        expect(outcome.attributes[:verification_status]).to eq("mismatch")
        expect(outcome.attributes[:matched_keywords]).to eq(["poland"])
      end
    end

    context "when another quoted phrase contains punctuation" do
      let(:query) { '"front-end/back-end developer" poland' }
      let(:page_text) { "Looking for a Front-end/back-end developer based in Poland" }

      it "matches the complete phrase" do
        expect(outcome.attributes).to include(
          verification_status: "verified",
          relevance_score: 100,
          matched_keywords: ["front-end/back-end developer", "poland"]
        )
      end
    end

    context "when only the shorter OR alternative is present" do
      let(:page_text) { "Ruby developer based in Poland" }

      it "keeps the existing OR semantics" do
        expect(outcome.attributes).to include(
          verification_status: "verified",
          relevance_score: 100,
          matched_keywords: %w[ruby poland]
        )
      end
    end
  end

  describe "ordinary HTTP access denials" do
    let(:fetch_result) do
      Results::PageFetcher::FetchResult.new(text: "", status: :error, status_code: 403)
    end

    it "keeps a plain 403 as a retryable HTTP error rather than a CAPTCHA" do
      expect(outcome.retryable).to be(true)
      expect(outcome.fetch_result.status).to eq(:error)
      expect(outcome.fetch_result).not_to be_captcha_detected
    end
  end
end
