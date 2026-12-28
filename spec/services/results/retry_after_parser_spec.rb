# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::RetryAfterParser, type: :service do
  describe ".seconds" do
    it "parses delta-seconds" do
      expect(described_class.seconds("120")).to eq(120)
    end

    it "parses an HTTP date relative to the supplied clock" do
      now = Time.utc(2026, 12, 28, 12, 0, 0)
      expect(described_class.seconds((now + 180).httpdate, now: now)).to eq(180)
    end

    it "clamps unreasonable values and ignores invalid headers" do
      expect(described_class.seconds("999999999")).to eq(described_class::MAX_SECONDS)
      expect(described_class.seconds("not-a-date")).to be_nil
    end
  end
end
