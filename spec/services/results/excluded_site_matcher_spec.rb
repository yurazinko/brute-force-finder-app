# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::ExcludedSiteMatcher do
  describe ".matches?" do
    it "matches the excluded host and its subdomains" do
      expect(described_class.matches?("https://spam.example/jobs/1", ["spam.example"])).to be(true)
      expect(described_class.matches?("https://jobs.spam.example/jobs/1", ["spam.example"])).to be(true)
    end

    it "does not match suffix lookalikes or unrelated hosts" do
      expect(described_class.matches?("https://notspam.example/jobs/1", ["spam.example"])).to be(false)
      expect(described_class.matches?("https://example.com/jobs/1", ["spam.example"])).to be(false)
    end

    it "normalizes www and URL schemes in the excluded site" do
      expect(described_class.matches?("https://www.spam.example/jobs/1", ["http://www.spam.example/path"])).to be(true)
    end
  end
end
