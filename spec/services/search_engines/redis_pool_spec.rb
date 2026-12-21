# frozen_string_literal: true

RSpec.describe SearchEngines do
  describe "REDIS_POOL" do
    it "is defined by the namespace file rather than the API client" do
      source_path = described_class.const_source_location(:REDIS_POOL)&.first

      expect(source_path).to eq(Rails.root.join("app/services/search_engines.rb").to_s)
      expect(described_class::REDIS_POOL).to respond_to(:with)
    end
  end
end
