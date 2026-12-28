# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::ResponseHeader, type: :service do
  Response = Struct.new(:code, :headers)

  describe ".read" do
    it "unwraps array-valued headers returned by HTTP response objects" do
      response = Response.new(200, {
                                "Content-Type" => ["text/html; charset=utf-8"],
                                "Location" => ["https://example.com/next"],
                                "cf-mitigated" => ["challenge"],
                                "Retry-After" => ["120"]
                              })

      expect(described_class.read(response, "content-type")).to eq("text/html; charset=utf-8")
      expect(described_class.read(response, "location")).to eq("https://example.com/next")
      expect(described_class.read(response, "CF-MITIGATED")).to eq("challenge")
      expect(described_class.read(response, "retry-after")).to eq("120")
    end

    it "supports case-insensitive lookup for ordinary hash headers" do
      response = Response.new(403, { "CF-Mitigated" => "challenge" })

      expect(described_class.read(response, "cf-mitigated")).to eq("challenge")
    end

    it "does not treat an HTTP response with an empty streamed body as nil" do
      response_class = Class.new do
        attr_reader :headers

        def initialize
          @headers = { "Content-Type" => ["text/html; charset=utf-8"] }
        end

        # HTTParty::Response overrides #nil? to reflect its body emptiness.
        def nil?
          true
        end
      end
      response = response_class.new

      expect(described_class.read(response, "content-type")).to eq("text/html; charset=utf-8")
    end

    it "returns nil when the response or requested header is absent" do
      expect(described_class.read(nil, "content-type")).to be_nil
      expect(described_class.read(Response.new(200, {}), "content-type")).to be_nil
    end
  end
end
