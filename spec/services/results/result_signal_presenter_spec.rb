# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::ResultSignalPresenter do
  let(:user) { create(:user) }
  let(:search) do
    create(
      :search,
      user: user,
      query_conditions: '(ruby OR "ruby on rails") (worldwide OR anywhere)'
    )
  end
  let(:preview) do
    "Ruby On Rails Developer Jobs In Remote jobs. Similar job categories. Front End..."
  end
  let(:result) do
    build(
      :result,
      search: search,
      content: preview,
      matched_keywords: [],
      verification_status: "unverified_captcha"
    )
  end

  describe ".call" do
    it "recovers the most specific matching phrase from an unverified search preview" do
      presentation = described_class.call(result, search: search)

      expect(presentation).to have_attributes(
        label: "Search preview signals (unverified):",
        keywords: ["ruby on rails"],
        source: "search-preview"
      )
    end

    it "does not expose preview matches when an excluded term is present" do
      search.update!(query_conditions: '(ruby OR "ruby on rails") -contract')
      result.content = "#{preview} Contract position."

      presentation = described_class.call(result, search: search)

      expect(presentation.keywords).to be_empty
      expect(presentation.source).to eq("none")
    end

    it "prefers keywords recovered from the fetched page over search preview text" do
      result.matched_keywords = ["ruby"]
      result.verification_status = "unverified_degraded"

      presentation = described_class.call(result, search: search)

      expect(presentation).to have_attributes(
        label: "Recovered page signals:",
        keywords: ["ruby"],
        source: "stored"
      )
    end

    it "does not use preview text to decorate a verified result" do
      result.verification_status = "verified"

      presentation = described_class.call(result, search: search)

      expect(presentation).to have_attributes(
        label: "Page matches:",
        keywords: [],
        source: "none"
      )
    end
  end
end
