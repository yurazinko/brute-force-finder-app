# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::CloudflareChallengeDetector, type: :service do
  Response = Struct.new(:code, :headers)

  describe ".reason" do
    it "treats cf-mitigated: challenge as authoritative regardless of HTTP status" do
      response = Response.new(200, { "cf-mitigated" => " challenge " })

      expect(described_class.reason(response, "")).to eq(:cf_mitigated_header)
    end

    it "matches the authoritative header name and value case-insensitively" do
      response = Response.new(200, { "CF-Mitigated" => "CHALLENGE" })

      expect(described_class.reason(response, "")).to eq(:cf_mitigated_header)
    end

    it "does not treat an ordinary Cloudflare 403 as a challenge" do
      response = Response.new(403, { "server" => "cloudflare", "cf-ray" => "ray-WAW" })

      expect(described_class.reason(response, "<h1>Access denied</h1>")).to be_nil
    end

    it "requires a Cloudflare-specific marker when the explicit header is absent" do
      response = Response.new(403, { "server" => "cloudflare" })

      expect(described_class.reason(response, "Enable JavaScript and cookies to continue.")).to be_nil
      expect(described_class.reason(response, "Checking your browser before accessing the site.")).to be_nil
      expect(described_class.reason(response, "Attention Required! | Cloudflare")).to be_nil
      expect(described_class.reason(response, "/cdn-cgi/challenge-platform/scripts/jsd/main.js")).to be_nil
    end

    it "recognizes a legacy Cloudflare challenge marker only with Cloudflare evidence and a blocked status" do
      response = Response.new(403, { "cf-ray" => "ray-WAW" })

      expect(described_class.reason(response, "<input name='__cf_chl_tk' value='token'>"))
        .to eq(:cloudflare_body_marker)
    end

    it "preserves the existing cf-chl marker used by Cloudflare challenge pages" do
      response = Response.new(403, { "server" => "cloudflare" })

      expect(described_class.reason(response, "cf-chl-xyz")).to eq(:cloudflare_body_marker)
    end

    it "does not classify a challenge-like body from a non-Cloudflare server" do
      response = Response.new(403, { "server" => "nginx" })

      expect(described_class.reason(response, "<input name='__cf_chl_tk' value='token'>")).to be_nil
    end

    it "does not treat a bare 403 or a Cloudflare analytics beacon as a CAPTCHA" do
      response = Response.new(403, { "server" => "cloudflare", "cf-ray" => "ray-WAW" })
      body = '<script src="https://static.cloudflareinsights.com/beacon.min.js"></script>'

      expect(described_class.reason(response, body)).to be_nil
    end
  end
end
