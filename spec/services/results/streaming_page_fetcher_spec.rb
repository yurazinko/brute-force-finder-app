# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::StreamingPageFetcher, type: :service do
  let(:target_url) { "https://example.com/stream_job" }
  let(:keyword_groups) { [%w[ruby rails], %w[remote fulltime]] }

  describe ".fetch_and_match" do
    it "instantiates StreamingPageFetcher and calls #fetch" do
      fetcher = instance_double(described_class)
      expect(described_class).to receive(:new)
        .with(target_url)
        .and_return(fetcher)
      expect(fetcher).to receive(:fetch)

      described_class.fetch_and_match(target_url, keyword_groups: keyword_groups)
    end

    it "routes all requests through TorHttpClient with TorSocksConnectionAdapter and without local DNS" do
      expect(Results::TorHttpClient.default_options[:connection_adapter])
        .to eq(Results::TorSocksConnectionAdapter)
      expect(Resolv).not_to receive(:getaddress)
      expect(Resolv).not_to receive(:getaddresses)
      expect(HTTParty).not_to receive(:get)

      stub_request(:get, target_url).to_return(
        status: 200,
        body: "<html><body><main><article><h1>Senior platform operations role</h1>" \
              "<p>Build and maintain reliable services for a distributed engineering team.</p>" \
              "<p>Work with infrastructure monitoring, deployment, incidents and service ownership.</p>" \
              "</article></main></body></html>"
      )

      result = described_class.new(target_url).fetch
      expect(%i[verified degraded]).to include(result.status)
    end
  end

  describe "#fetch" do
    subject(:fetch) { described_class.new(target_url).fetch }

    before do
      allow(Resolv).to receive(:getaddresses).with("example.com").and_return(["93.184.216.34"])
    end

    context "when matching keywords appear in a similar-jobs block before the main content" do
      let(:sidebar_chunk) do
        "<html><body><aside class='similar-jobs'><h2>Similar jobs</h2>" \
          "Ruby Rails remote backend developer vacancy full time. #{'Unrelated listing text ' * 1_000}</aside>"
      end
      let(:main_chunk) do
        "<main><article><h1>Infrastructure operations specialist</h1>" \
          "<p>Maintain monitoring and deployment workflows for a distributed engineering organization.</p>" \
          "<p>Improve incident response, service ownership, reliability and operational documentation.</p>" \
          "</article></main></body></html>"
      end

      before do
        allow(Results::TorHttpClient).to receive(:get) do |_uri, **_options, &block|
          block.call(sidebar_chunk)
          block.call(main_chunk)
          nil
        end
      end

      it "reads the rest of the bounded page and excludes the unrelated sidebar from verification text" do
        result = fetch

        expect(%i[verified degraded]).to include(result.status)
        expect(result.text).to include("infrastructure operations specialist")
        ["ruby", "rails", "remote", "similar jobs"].each do |phrase|
          expect(result.text).not_to include(phrase)
        end
      end
    end

    context "when ignored tags are present in stream" do
      let(:html_stream) do
        "<html><head><script>var keyword = 'ruby';</script><style>.remote { color: red; }</style></head>" \
          "<body><main><article><h1>Platform engineering opportunity</h1>" \
          "<p>We need an experienced Rails engineer with Fulltime commitment across a distributed team.</p>" \
          "<p>Own deployment processes, production reliability, monitoring and technical documentation.</p>" \
          "</article></main></body></html>"
      end

      before do
        stub_request(:get, target_url).to_return(body: html_stream)
      end

      it "ignores text inside script, style, and nav tags" do
        result = fetch

        expect(%i[verified degraded]).to include(result.status)
        ["var keyword", "color: red", "ruby", "remote"].each do |phrase|
          expect(result.text).not_to include(phrase)
        end
        expect(result.text).to include("rails engineer with fulltime commitment")
      end
    end

    context "when CAPTCHA indicator is detected in initial chunk" do
      let(:captcha_chunk) { "<html><head><title>Just a moment...</title></head><body>cf-chl-xyz</body></html>" }

      before do
        stub_request(:get, target_url).to_return(
          status: 403,
          headers: { "Server" => "cloudflare" },
          body: captcha_chunk
        )
      end

      it "aborts stream and returns captcha FetchResult" do
        result = fetch

        expect(result).to be_captcha_detected
        expect(result.text).to be_empty
      end
    end

    context "when the server returns a CAPTCHA or challenge status" do
      [403, 429, 503].each do |status_code|
        it "returns an HTTP error for status #{status_code} without a specific challenge marker" do
          stub_request(:get, target_url).to_return(status: status_code, body: "temporarily unavailable")

          result = fetch

          expect(result).to be_error
          expect(result).not_to be_captcha_detected
          expect(result.status_code).to eq(status_code)
        end
      end
    end

    context "when Cloudflare returns a non-success response" do
      before do
        stub_request(:get, target_url)
          .to_return(status: 502, headers: { "Server" => "cloudflare" }, body: "cf-chl-xyz challenge")
      end

      it "treats the response as a CAPTCHA challenge" do
        result = fetch

        expect(result).to be_captcha_detected
        expect(result.status_code).to eq(502)
      end
    end

    context "when a large first chunk contains a CAPTCHA marker" do
      before do
        body = "<html><body>#{'a' * 20_000} cf-chl-xyz#{'b' * 20_000}</body></html>"
        stub_request(:get, target_url).to_return(status: 403, headers: { "Server" => "cloudflare" }, body: body)
      end

      it "checks the first 32 KB even when the first chunk exceeds that size" do
        result = fetch

        expect(result).to be_captcha_detected
        expect(result.text).to be_empty
      end
    end

    context "when the destination resolves to a private IP address" do
      before do
        allow(Resolv).to receive(:getaddresses).with("127.0.0.1").and_return(["127.0.0.1"])
      end

      it "blocks the request before making an HTTP call" do
        expect(Results::TorHttpClient).not_to receive(:get)

        result = described_class.new("http://127.0.0.1/admin", keyword_groups: keyword_groups).fetch

        expect(result).to be_error
      end
    end

    context "when a safe result redirects to a private address" do
      let(:private_redirect) { "http://127.0.0.1:3000/admin" }

      before do
        allow(Resolv).to receive(:getaddresses).with("127.0.0.1").and_return(["127.0.0.1"])
        stub_request(:get, target_url).to_return(status: 302, headers: { "Location" => private_redirect })
      end

      it "rejects the redirect before requesting the private address" do
        result = fetch

        expect(result).to be_error
        expect(a_request(:get, private_redirect)).not_to have_been_made
      end
    end

    context "when following a safe redirect" do
      let(:redirect_url) { "https://example.com/redirected_page" }

      before do
        stub_request(:get, target_url).to_return(status: 302, headers: { "Location" => redirect_url })
        stub_request(:get, redirect_url)
          .to_return(
            status: 200,
            body: "<html><body><main><article><h1>Senior platform engineer role</h1>" \
                  "<p>Maintain infrastructure workflows and improve operational reliability for teams.</p>" \
                  "<p>Coordinate monitoring, production support, service ownership and documentation.</p>" \
                  "</article></main></body></html>"
          )
      end

      it "follows the redirect and extracts the final page" do
        result = fetch

        expect(%i[verified degraded]).to include(result.status)
        expect(result.text).to include("infrastructure workflows")
      end
    end

    context "when response exceeds MAX_BYTES limit" do
      let(:huge_chunk) do
        "<html><body><main><article><h1>Infrastructure engineer opportunity</h1>" \
          "<p>Maintain production monitoring, deployments and incident response for a distributed team.</p>" \
          "<p>#{'operational reliability documentation engineering ownership ' * 40_000}</p>" \
          "</article></main></body></html>"
      end

      before do
        stub_request(:get, target_url).to_return(body: huge_chunk)
      end

      it "marks a byte-limited page as degraded and keeps the buffered response within the size limit" do
        result = fetch

        expect(result.status).to eq(:degraded)
        expect(result.truncated).to be(true)
        expect(result.text.bytesize).to be <= described_class::MAX_BYTES
      end
    end

    context "when the server returns a non-success HTTP status" do
      [404, 410, 500].each do |status_code|
        it "does not verify a page returned with HTTP #{status_code}" do
          stub_request(:get, target_url).to_return(
            status: status_code,
            headers: { "Content-Type" => "text/html" },
            body: "<html><body><main><p>Ruby developer page</p></main></body></html>"
          )

          result = fetch

          expect(result.status).to eq(:error)
          expect(result.status_code).to eq(status_code)
        end
      end
    end

    context "when response content type is not HTML" do
      it "matches short text/plain bodies without applying HTML extraction thresholds" do
        stub_request(:get, target_url).to_return(
          status: 200,
          headers: { "Content-Type" => "text/plain; charset=utf-8" },
          body: "C# id_rsa api_key"
        )

        result = fetch
        expect(result.status).to eq(:verified)
        expect(result.text).to eq("c# id_rsa api_key")
        expect(result.content_type).to eq("text/plain")
      end

      it "sniffs short plain-text responses when the server omits Content-Type" do
        stub_request(:get, target_url).to_return(status: 200, body: "C# id_rsa api_key")

        result = fetch

        expect(result.status).to eq(:verified)
        expect(result.content_type).to eq("text/plain")
        expect(result.text).to eq("c# id_rsa api_key")
      end

      it "does not pass PDF or binary content through the HTML extractor" do
        stub_request(:get, target_url).to_return(
          status: 200,
          headers: { "Content-Type" => "application/pdf" },
          body: "%PDF-1.7 binary payload"
        )

        expect(fetch.status).to eq(:unsupported_content_type)
      end
    end

    context "when connection drops or fails" do
      before do
        stub_request(:get, target_url).to_raise(SocketError.new("Connection refused"))
      end

      it "handles exception, logs warning and returns error status" do
        expect(Rails.logger).to receive(:warn).with(/Failed to fetch/)

        result = fetch
        expect(result).to be_error
        expect(result.status_code).to be_nil
      end
    end
  end
end
