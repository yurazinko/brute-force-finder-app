# frozen_string_literal: true

require "rails_helper"

RSpec.describe RequestIdentity, type: :service do
  it "uses one transparent application identity by default" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("BRUTE_FORCE_FINDER_USER_AGENT").and_return(nil)
    allow(ENV).to receive(:[]).with("RESULTS_FETCHER_USER_AGENT").and_return(nil)

    expect(described_class.user_agent).to eq(described_class::DEFAULT_USER_AGENT)
    expect(described_class.user_agent).not_to include("Mozilla/")
  end

  it "supports an operator-configured descriptive identity" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("BRUTE_FORCE_FINDER_USER_AGENT").and_return("ExampleCrawler/2.0 (+https://example.test/contact)")

    expect(described_class.user_agent).to eq("ExampleCrawler/2.0 (+https://example.test/contact)")
  end

  it "builds explicit API headers without inventing a referrer or forwarding address" do
    headers = described_class.headers(accept: "application/json", content_type: "application/json")

    expect(headers).to include(
      "User-Agent" => described_class.user_agent,
      "Accept" => "application/json",
      "Content-Type" => "application/json",
      "Accept-Language" => described_class::DEFAULT_ACCEPT_LANGUAGE
    )
    expect(headers).not_to have_key("Referer")
    expect(headers).not_to have_key("X-Forwarded-For")
  end
end
