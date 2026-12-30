# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::PageLoadStateDetector, type: :service do
  describe ".navigation" do
    it "extracts a short meta refresh navigation with a relative target" do
      html = '<html><head><meta http-equiv="refresh" content="1.5; URL=\'/jobs/42\'"></head></html>'

      navigation = described_class.navigation(html)

      expect(navigation).to have_attributes(url: "/jobs/42", delay: 1.5, source: :meta_refresh)
    end

    it "ignores meta refreshes that would exceed the bounded wait" do
      html = '<meta http-equiv="refresh" content="30;url=https://example.com/later">'

      expect(described_class.navigation(html)).to be_nil
    end

    it "recognizes the HTTP Refresh response header" do
      navigation = described_class.navigation("<html></html>", refresh_header: "0; url=/jobs/redirected")

      expect(navigation).to have_attributes(url: "/jobs/redirected", delay: 0.0, source: :refresh_header)
    end

    it "recognizes JavaScript location redirects in a loading shell" do
      html = <<~HTML
        <html><body>
          <div class="page-loader">Redirecting...</div>
          <script>window.location.replace("/jobs/42");</script>
        </body></html>
      HTML

      navigation = described_class.navigation(html)

      expect(navigation).to have_attributes(url: "/jobs/42", source: :javascript)
    end

    it "does not follow a JavaScript location assignment when the page already has content" do
      html = <<~HTML
        <html><body><main>
          <h1>Senior Rails engineer</h1>
          #{'<p>Build and maintain reliable backend services for product teams.</p>' * 8}
          <script>window.location.href = "/tracking-pixel";</script>
        </main></body></html>
      HTML

      expect(described_class.navigation(html)).to be_nil
    end

    it "rejects javascript and data URLs as navigation targets" do
      html = '<meta http-equiv="refresh" content="0;url=javascript:alert(1)">'

      expect(described_class.navigation(html)).to be_nil
    end
  end

  describe ".loading?" do
    it "detects spinner and loader shells with little visible text" do
      html = '<html><body><div class="page-spinner" aria-busy="true">Loading...</div></body></html>'

      expect(described_class.loading?(html, content_type: "text/html")).to be(true)
    end

    it "detects an empty JavaScript application root" do
      html = '<html><body><div id="root"></div><script src="/assets/app.js"></script></body></html>'

      expect(described_class.loading?(html, content_type: "text/html")).to be(true)
    end

    it "detects an empty HTML response" do
      expect(described_class.loading?("", content_type: "text/html; charset=utf-8")).to be(true)
    end

    it "does not classify a content-rich page with a spinner widget as a loading shell" do
      html = <<~HTML
        <html><body><main>
          <div class="spinner">Loading recommendations</div>
          <h1>Senior Rails engineer</h1>
          #{'<p>Build and maintain reliable backend services for product teams.</p>' * 12}
        </main></body></html>
      HTML

      expect(described_class.loading?(html, content_type: "text/html")).to be(false)
    end

    it "does not classify an ordinary short text response as an HTML loading shell" do
      expect(described_class.loading?("C# developer", content_type: "text/plain")).to be(false)
    end
  end
end
