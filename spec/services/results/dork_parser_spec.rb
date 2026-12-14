# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::DorkParser do
  describe ".parse_groups" do
    it "omits standalone stop words quoted by the visual Dork Builder" do
      query = '("Ruby") ("on") ("Rails") ("developer")'

      expect(described_class.parse_groups(query)).to eq([["Ruby"], ["Rails"], ["developer"]])
    end

    it "omits standalone stop words in a quoted query without builder parentheses" do
      expect(described_class.parse_groups('"Ruby" "on" "Rails"')).to eq([["Ruby"], ["Rails"]])
    end

    it "preserves stop words inside a multi-word quoted phrase" do
      expect(described_class.parse_groups('"Ruby on Rails"')).to eq([["Ruby on Rails"]])
    end

    it "preserves stop words inside a multi-word phrase in an OR group" do
      expect(described_class.parse_groups('( "Ruby on Rails" OR "Rails developer" )')).to eq(
        [["Ruby on Rails", "Rails developer"]]
      )
    end

    it "continues to omit unquoted stop words" do
      expect(described_class.parse_groups("ruby on rails developer")).to eq(
        [["ruby"], ["rails"], ["developer"]]
      )
    end

    it "does not modify quoted non-stopword single terms" do
      expect(described_class.parse_groups('"onboarding" "Rails"')).to eq([["onboarding"], ["Rails"]])
    end
  end

  describe ".parse" do
    it "collects NOT and unary minus terms separately from required groups" do
      parsed = described_class.parse("python NOT django -flask -site:spam.example")

      expect(parsed.groups).to eq([["python"]])
      expect(parsed.excluded_terms).to contain_exactly("django", "flask")
      expect(parsed.excluded_sites).to contain_exactly("spam.example")
    end

    it "does not turn a negative site operator into a keyword or excluded term" do
      parsed = described_class.parse("-site:spam.example python")

      expect(parsed.groups).to eq([["python"]])
      expect(parsed.excluded_terms).to be_empty
      expect(parsed.excluded_sites).to contain_exactly("spam.example")
    end

    it "preserves slash-containing identifiers and quoted phrases" do
      expect(described_class.parse_groups('CI/CD "front-end/back-end developer"')).to eq(
        [["CI/CD"], ["front-end/back-end developer"]]
      )
    end

    it "converts OR mixed with AND into equivalent CNF groups" do
      expect(described_class.parse_groups("x OR (y z)")).to eq([%w[x y], %w[x z]])
    end

    it "handles nested parentheses without leaking punctuation into keyword groups" do
      expect(described_class.parse_groups("((python OR ruby) AND (django OR rails))")).to eq(
        [%w[python ruby], %w[django rails]]
      )
    end
  end
end
