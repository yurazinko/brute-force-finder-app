# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::PageFetcher, type: :service do
  let(:target_url) { "https://example.com/job_offer" }

  describe ".fetch" do
    context "when keyword_groups are present" do
      let(:keyword_groups) { [%w[ruby rails]] }

      it "delegates execution to Results::StreamingPageFetcher" do
        expect(Results::StreamingPageFetcher).to receive(:fetch_and_match)
          .with(target_url, keyword_groups: keyword_groups)

        described_class.fetch(target_url, keyword_groups: keyword_groups)
      end
    end

    context "when keyword_groups are empty" do
      it "still uses the bounded streaming fetcher" do
        expect(Results::StreamingPageFetcher).to receive(:fetch_and_match)
          .with(target_url, keyword_groups: [])

        described_class.fetch(target_url)
      end
    end
  end

  describe "#fetch" do
    subject(:fetch) { described_class.new(target_url).fetch }

    let(:default_headers) { { "Content-Type" => "text/html" } }

    it "routes all requests through TorHttpClient with TorSocksConnectionAdapter and without local DNS" do
      expect(Results::TorHttpClient.default_options[:connection_adapter])
        .to eq(Results::TorSocksConnectionAdapter)
      expect(Resolv).not_to receive(:getaddress)
      expect(Resolv).not_to receive(:getaddresses)
      expect(HTTParty).not_to receive(:get)

      body = "<html><body><main><article><h1>Ruby remote platform engineer</h1>" \
             "<p>Build and maintain reliable backend services for a distributed engineering organization.</p>" \
             "<p>Own production monitoring, deployment workflows, incident response and technical documentation.</p>" \
             "</article></main></body></html>"
      stub_request(:get, target_url).to_return(status: 200, body: body)

      result = described_class.new(target_url).fetch
      expect(%i[verified degraded]).to include(result.status)
      expect(result.text).to include("build and maintain reliable backend services")
    end

    context "when request is successful and contains valid HTML" do
      let(:html_body) do
        <<~HTML
          <!DOCTYPE html>
          <html>
            <head>
              <title>Job Page</title>
              <style>body { color: red; }</style>
              <script>console.log("secret");</script>
            </head>
            <body>
              <nav>Navigation Bar</nav>
              <header>Header Content</header>
              <main>
                <article>
                  <h1>Senior Ruby Developer</h1>
                  <p>We are looking for an experienced Rails engineer to maintain reliable backend services.</p>
                  <p>Collaborate with distributed product teams, improve production monitoring and own deployments.</p>
                </article>
              </main>
              <footer>Footer Content</footer>
            </body>
          </html>
        HTML
      end

      before do
        stub_request(:get, target_url)
          .to_return(status: 200, body: html_body, headers: default_headers)
      end

      it "returns extracted main content without scripts, navigation or page chrome" do
        result = fetch

        expect(%i[verified degraded]).to include(result.status)
        ["console.log", "body { color: red; }", "Navigation Bar", "Header Content", "Footer Content"].each do |phrase|
          expect(result.text).not_to include(phrase.downcase)
        end
        expect(result.text).to include("senior ruby developer")
        expect(result.text).to include("experienced rails engineer")
      end
    end

    context "when page size exceeds MAX_BODY_SIZE" do
      let(:large_body) do
        padding = "operational reliability engineering documentation " * 45_000
        "<html><body><main><article><h1>Platform engineer</h1><p>#{padding}</p></article></main></body></html>"
      end

      before do
        stub_request(:get, target_url)
          .to_return(status: 200, body: large_body, headers: default_headers)
      end

      it "marks a byte-limited extraction as degraded and parses only the bounded body" do
        result = fetch
        expect(result.status).to eq(:degraded)
        expect(result.truncated).to be(true)
        expect(result.text.bytesize).to be <= described_class::MAX_BODY_SIZE
      end
    end

    context "when CAPTCHA is detected" do
      context "via HTTP status codes" do
        [403, 429, 503].each do |status_code|
          it "treats HTTP #{status_code} as an error unless a Cloudflare challenge is identified" do
            stub_request(:get, target_url).to_return(status: status_code, body: "Access Blocked")

            result = fetch
            expect(result).to be_error
            expect(result).not_to be_captcha_detected
            expect(result.text).to be_empty
          end
        end
      end

      context "via Cloudflare response headers" do
        it "returns captcha status for a Cloudflare challenge marker on a blocked response" do
          stub_request(:get, target_url)
            .to_return(
              status: 502,
              headers: { "Server" => "cloudflare" },
              body: "__cf_chl_tk=challenge-token challenge"
            )

          result = fetch
          expect(result).to be_captcha_detected
        end
      end

      context "via body text indicator matching" do
        it "does not flag generic human-verification text without Cloudflare evidence" do
          stub_request(:get, target_url)
            .to_return(status: 200, body: "<html><body>Please Verify You Are A Human</body></html>")

          result = fetch
          expect(result).not_to be_captcha_detected
        end
      end

      it "does not treat generic JavaScript notices or Ray IDs as CAPTCHA by themselves" do
        stub_request(:get, target_url).to_return(
          status: 200,
          body: "<html><body>Please enable JavaScript. Ray ID: 12345. " \
                "You are being redirected to the job listing.</body></html>"
        )

        result = fetch
        expect(result).not_to be_captcha_detected
      end
    end

    context "when network or standard HTTP error occurs" do
      before do
        stub_request(:get, target_url).to_timeout
      end

      it "logs warning and returns error FetchResult" do
        expect(Rails.logger).to receive(:warn).with(/Failed to fetch/)

        result = fetch
        expect(result).to be_error
        expect(result.text).to be_empty
      end
    end

    context "when SSRF security and IP validations apply" do
      let(:unsafe_urls) do
        [
          "http://127.0.0.1/admin",
          "http://localhost:3000/secret",
          "http://10.0.0.1/internal",
          "http://192.168.1.100/dashboard",
          "http://169.254.169.254/latest/meta-data/",
          "ftp://example.com/file"
        ]
      end

      it "blocks unsafe or private IP destinations and logs warning as error status" do
        unsafe_urls.each do |bad_url|
          fetcher = described_class.new(bad_url)
          result = fetcher.fetch

          expect(result).to be_error
          expect(result.text).to be_empty
        end
      end
    end

    context "when handling safe HTTP redirects" do
      let(:redirect_url) { "https://example.com/redirected_page" }

      before do
        stub_request(:get, target_url)
          .to_return(status: 302, headers: { "Location" => redirect_url })

        redirected_body = "<html><body><main><article><h1>Redirected platform role</h1>" \
                          "<p>Maintain distributed infrastructure services, deployment pipelines " \
                          "and production monitoring.</p>" \
                          "<p>Coordinate incident response, reliability improvements " \
                          "and engineering documentation.</p>" \
                          "</article></main></body></html>"
        stub_request(:get, redirect_url)
          .to_return(status: 200, body: redirected_body, headers: default_headers)
      end

      it "follows redirect chain safely up to the limit and fetches final content" do
        result = fetch
        expect(%i[verified degraded]).to include(result.status)
        expect(result.text).to include("maintain distributed infrastructure services")
      end
    end

    context "when redirect chain exceeds maximum limit" do
      before do
        stub_request(:get, "https://example.com/job_offer")
          .to_return(status: 302, headers: { "Location" => "https://example.com/loop1" })
        stub_request(:get, "https://example.com/loop1")
          .to_return(status: 302, headers: { "Location" => "https://example.com/loop2" })
        stub_request(:get, "https://example.com/loop2")
          .to_return(status: 302, headers: { "Location" => "https://example.com/loop3" })
        stub_request(:get, "https://example.com/loop3")
          .to_return(status: 302, headers: { "Location" => "https://example.com/loop4" })
      end

      it "halts and returns error status" do
        result = fetch
        expect(result).to be_error
      end
    end
  end
end
