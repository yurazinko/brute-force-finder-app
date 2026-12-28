# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::RedirectReferrer, type: :service do
  describe ".for" do
    it "keeps same-origin path while removing query strings and fragments" do
      source = URI("https://example.com/search?token=secret#results")
      destination = URI("https://example.com/jobs/1")

      expect(described_class.for(source, destination)).to eq("https://example.com/search")
    end

    it "removes URL credentials before sending a same-origin referrer" do
      source = URI("https://user:password@example.com/private/path?token=secret")
      destination = URI("https://example.com/jobs/1")

      expect(described_class.for(source, destination)).to eq("https://example.com/private/path")
    end

    it "sends only the source origin across hosts" do
      source = URI("https://example.com/private/search?query=secret")
      destination = URI("https://jobs.example.net/role")

      expect(described_class.for(source, destination)).to eq("https://example.com/")
    end

    it "does not send a referrer when redirecting from HTTPS to HTTP" do
      source = URI("https://example.com/job/1")
      destination = URI("http://legacy.example.net/job/1")

      expect(described_class.for(source, destination)).to be_nil
    end
  end
end
