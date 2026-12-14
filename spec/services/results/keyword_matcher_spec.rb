# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::KeywordMatcher do
  describe ".include?" do
    it "uses word boundaries for ordinary words" do
      expect(described_class.include?("JavaScript email Google", "java")).to be(false)
      expect(described_class.include?("JavaScript email Google", "ai")).to be(false)
      expect(described_class.include?("JavaScript email Google", "go")).to be(false)
      expect(described_class.include?("Go is a language", "go")).to be(true)
    end

    it "matches punctuation-bearing identifiers as whole terms" do
      expect(described_class.include?("I use C# and id_rsa with api_key", "C#")).to be(true)
      expect(described_class.include?("I use C# and id_rsa with api_key", "id_rsa")).to be(true)
      expect(described_class.include?("I use C# and id_rsa with api_key", "api_key")).to be(true)
      expect(described_class.include?("The #hashtag appears here", "#hashtag")).to be(true)
      expect(described_class.include?("The CSharp language", "C#")).to be(false)
    end

    it "matches NFC keywords against NFD page text" do
      expect(described_class.include?("cafe\u0301", "caf\u00e9")).to be(true)
    end
  end
end
