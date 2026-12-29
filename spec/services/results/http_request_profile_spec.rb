# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::HttpRequestProfile, type: :service do
  it "uses a stable configured user agent and one proxy host for the fetch lifetime" do
    profile = described_class.new(user_agent: "CrawlerTest/1.0", proxy_hosts: "tor_1,tor_2")

    expect(profile.headers["User-Agent"]).to eq("CrawlerTest/1.0")
    expect(profile.headers["User-Agent"]).to eq("CrawlerTest/1.0")
    expect(%w[tor_1 tor_2]).to include(profile.tor_proxy_host)
  end

  it "uses the shared transparent crawler identity by default" do
    profile = described_class.new(proxy_hosts: "tor_1")

    expect(profile.headers["User-Agent"]).to eq(RequestIdentity.user_agent)
    expect(profile.headers["User-Agent"]).not_to include("Mozilla/")
  end

  it "honours an operator-configured user agent" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("RESULTS_FETCHER_USER_AGENT").and_return("BruteForceFinderTest/2.0")

    profile = described_class.new(proxy_hosts: "tor_1")

    expect(profile.headers["User-Agent"]).to eq("BruteForceFinderTest/2.0")
  end

  it "adds a referrer only when an actual redirect source is provided" do
    profile = described_class.new(user_agent: "CrawlerTest/1.0", proxy_hosts: "tor_1")

    expect(profile.headers).not_to have_key("Referer")
    expect(profile.headers(referer: "https://example.com/")["Referer"]).to eq("https://example.com/")
  end
end
