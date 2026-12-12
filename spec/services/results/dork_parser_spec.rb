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
      expect(described_class.parse_groups('("Ruby on Rails" OR "Rails developer")')).to eq(
        [["Ruby on Rails", "Rails developer"]]
      )
    end

    it "continues to omit unquoted stop words" do
      expect(described_class.parse_groups("ruby on rails developer")).to eq(
        [["ruby"], ["rails"], ["developer"]]
      )
    end

    it "does not modify quoted non-stopword single terms" do
      expect(described_class.parse_groups('"onboarding" "Rails"')).to eq(
        [["onboarding"], ["Rails"]]
      )
    end
  end
end
