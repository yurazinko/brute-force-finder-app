# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::DomainThrottle do
  let(:redis) { instance_double(Redis) }

  before do
    allow(Sidekiq).to receive(:redis).and_yield(redis)
  end

  it "acquires a domain throttle atomically with Redis SET NX EX" do
    expect(redis).to receive(:set).with(
      "domain_throttle:example.com", "1", nx: true, ex: 3
    ).and_return("OK")

    expect(described_class.acquire?("Example.com")).to be(true)
  end

  it "returns false when another worker already holds the throttle" do
    allow(redis).to receive(:set).and_return(nil)

    expect(described_class.acquire?("example.com")).to be(false)
  end

  it "rejects an empty domain or non-positive TTL" do
    expect { described_class.acquire?(" ") }.to raise_error(ArgumentError, /Domain is required/)
    expect { described_class.acquire?("example.com", expires_in: 0.seconds) }
      .to raise_error(ArgumentError, /TTL must be positive/)
  end

  describe ".reserve" do
    it "reserves the next free slot atomically with a Lua script and returns the delay in seconds" do
      expect(redis).to receive(:call).with(
        "EVAL", described_class::RESERVE_SCRIPT, 1, "domain_slot:example.com", 3000
      ).and_return(4500)

      expect(described_class.reserve("Example.com")).to eq(4.5)
    end

    it "returns 0.0 when the domain is free" do
      allow(redis).to receive(:call).and_return(0)

      expect(described_class.reserve("example.com")).to eq(0.0)
    end

    it "rejects an empty domain or non-positive interval" do
      expect { described_class.reserve(" ") }.to raise_error(ArgumentError, /Domain is required/)
      expect { described_class.reserve("example.com", interval: 0.seconds) }
        .to raise_error(ArgumentError, /interval must be positive/)
    end
  end
end
