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

    it "does not treat an HTTP response with an empty streamed body as a missing response" do
      response_class = Class.new do
        attr_reader :code

        def initialize
          @code = 200
        end

        # HTTParty::Response overrides #nil? to reflect its body emptiness.
        def nil?
          true
        end
      end

      result = described_class.new(target_url).send(:successful_response?, response_class.new, "")

      expect(result).to be(true)
    end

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

    context "when building outbound request headers" do
      it "uses one stable, explicit user agent and does not invent an initial referrer" do
        stub_request(:get, target_url).to_return(
          status: 200,
          body: "<html><body><main><article><h1>Platform engineer</h1>" \
                "<p>Build reliable services and maintain production systems for engineering teams.</p>" \
                "<p>Own monitoring, deployments, incident response and operational documentation.</p>" \
                "</article></main></body></html>"
        )

        fetch

        expected_agent = ENV["RESULTS_FETCHER_USER_AGENT"].presence || Results::PageFetcher::USER_AGENT
        expect(a_request(:get, target_url).with do |request|
          request.headers["User-Agent"] == expected_agent && !request.headers.key?("Referer")
        end).to have_been_made.once
      end

      it "uses the actual redirecting page as the same-origin referrer and keeps the same user agent" do
        redirect_url = "https://example.com/redirected-page"
        stub_request(:get, target_url).to_return(status: 302, headers: { "Location" => redirect_url })
        stub_request(:get, redirect_url).to_return(
          status: 200,
          body: "<html><body><main><article><h1>Platform engineer</h1>" \
                "<p>Build reliable services and maintain production systems for engineering teams.</p>" \
                "<p>Own monitoring, deployments, incident response and operational documentation.</p>" \
                "</article></main></body></html>"
        )

        fetch

        expected_agent = ENV["RESULTS_FETCHER_USER_AGENT"].presence || Results::PageFetcher::USER_AGENT
        expect(a_request(:get, redirect_url).with(
                 headers: { "Referer" => target_url, "User-Agent" => expected_agent }
               )).to have_been_made.once
      end

      it "reduces cross-origin referrers to the source origin and omits them on HTTPS downgrade" do
        cross_origin_url = "https://jobs.example.net/role"
        stub_request(:get, target_url).to_return(status: 302, headers: { "Location" => cross_origin_url })
        stub_request(:get, cross_origin_url).to_return(
          status: 302, headers: { "Location" => "http://legacy.example.org/role" }
        )
        stub_request(:get, "http://legacy.example.org/role").to_return(status: 403, body: "Access denied")

        fetch

        expect(a_request(:get, cross_origin_url).with(headers: { "Referer" => "https://example.com/" }))
          .to have_been_made.once
        expect(a_request(:get, "http://legacy.example.org/role").with do |request|
          !request.headers.key?("Referer")
        end).to have_been_made.once
      end
    end

    context "when CAPTCHA indicator is detected in initial chunk" do
      let(:captcha_chunk) do
        "<html><head><title>Just a moment...</title></head>" \
          "<body>__cf_chl_tk=challenge-token</body></html>"
      end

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
        expect(result.captcha_reason).to eq(:cloudflare_body_marker)
        expect(result.text).to be_empty
      end
    end

    context "when a Cloudflare 403 is not a challenge page" do
      it "keeps an ordinary access-denied response as an HTTP error" do
        stub_request(:get, target_url).to_return(
          status: 403,
          headers: { "Server" => "cloudflare", "cf-ray" => "test-ray-WAW" },
          body: "<html><body><h1>Access denied</h1><p>Your request is not permitted.</p></body></html>"
        )

        result = fetch

        expect(result.status).to eq(:error)
        expect(result.status_code).to eq(403)
        expect(result).not_to be_permanent
        expect(result).not_to be_captcha_detected
      end

      it "recognizes the established cf-chl token when Cloudflare confirms a blocked response" do
        stub_request(:get, target_url).to_return(
          status: 403,
          headers: { "Server" => "cloudflare", "cf-ray" => "test-ray-WAW" },
          body: "<html><body><code>cf-chl-example</code><p>Access denied</p></body></html>"
        )

        result = fetch

        expect(result).to be_captcha_detected
        expect(result.captcha_reason).to eq(:cloudflare_body_marker)
      end

      it "does not treat the Cloudflare JavaScript-detection asset as a challenge marker" do
        stub_request(:get, target_url).to_return(
          status: 403,
          headers: { "Server" => "cloudflare", "cf-ray" => "test-ray-WAW" },
          body: '<html><body><script src="/cdn-cgi/challenge-platform/scripts/jsd/main.js"></script>' \
                "<p>Access denied</p></body></html>"
        )

        result = fetch

        expect(result.status).to eq(:error)
        expect(result).not_to be_captcha_detected
      end

      it "requires a distinctive challenge marker rather than generic JavaScript instructions" do
        stub_request(:get, target_url).to_return(
          status: 403,
          headers: { "Server" => "cloudflare" },
          body: "Enable JavaScript and cookies to continue."
        )

        expect(fetch).not_to be_captcha_detected
      end
    end

    it "recognizes Cloudflare's explicit cf-mitigated challenge header even without a body" do
      stub_request(:get, target_url).to_return(
        status: 403,
        headers: { "cf-mitigated" => "challenge" },
        body: ""
      )

      result = fetch

      expect(result).to be_captcha_detected
      expect(result.captcha_reason).to eq(:cf_mitigated_header)
    end

    it "recognizes the authoritative Cloudflare challenge header regardless of HTTP status" do
      stub_request(:get, target_url).to_return(
        status: 200,
        headers: { "cf-mitigated" => "challenge" },
        body: "<html><body><h1>Checking your browser</h1></body></html>"
      )

      result = fetch

      expect(result).to be_captcha_detected
      expect(result.captcha_reason).to eq(:cf_mitigated_header)
      expect(a_request(:get, target_url)).to have_been_made.once
    end

    it "does not classify Cloudflare analytics assets as a challenge on an ordinary 403" do
      stub_request(:get, target_url).to_return(
        status: 403,
        headers: { "Server" => "cloudflare", "cf-ray" => "test-ray-WAW" },
        body: '<html><body><script src="https://static.cloudflareinsights.com/beacon.min.js"></script>' \
              "<h1>Access denied</h1><p>The requested resource is not available.</p></body></html>"
      )

      result = fetch

      expect(result.status).to eq(:error)
      expect(result).not_to be_captcha_detected
    end

    it "treats a missing HTTP response as a fetch error instead of an empty page" do
      allow(Results::TorHttpClient).to receive(:get).and_return(nil)

      result = fetch

      expect(result.status).to eq(:error)
      expect(result.status_code).to be_nil
      expect(result.text).to be_empty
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
          .to_return(status: 502, headers: { "Server" => "cloudflare" }, body: "__cf_chl_tk=challenge-token challenge")
      end

      it "treats the response as a CAPTCHA challenge" do
        result = fetch

        expect(result).to be_captcha_detected
        expect(result.captcha_reason).to eq(:cloudflare_body_marker)
        expect(result.status_code).to eq(502)
      end
    end

    context "when a large first chunk contains a CAPTCHA marker" do
      before do
        body = "<html><body>#{'a' * 20_000} __cf_chl_tk=challenge-token#{'b' * 20_000}</body></html>"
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

    context "when a server mislabels HTML as binary content" do
      it "sniffs the HTML document and extracts its content" do
        stub_request(:get, target_url).to_return(
          status: 200,
          headers: { "Content-Type" => "application/octet-stream" },
          body: "\uFEFF<!-- cache metadata -->\n<!doctype html><html><body><main><article>" \
                "<h1>Platform engineer</h1><p>Build reliable services and maintain production systems.</p>" \
                "<p>Own monitoring, deployments, incident response and documentation.</p>" \
                "</article></main></body></html>".b
        )

        result = fetch

        expect(%i[verified degraded]).to include(result.status)
        expect(result.content_type).to eq("text/html")
        expect(result.text).to include("platform engineer")
      end
    end

    it "decodes mislabelled HTML according to its declared character set" do
      html = "<html><body><main><article><h1>Caf\xE9 engineer</h1>" \
             "<p>Build reliable services and maintain production systems for teams.</p>" \
             "<p>Own monitoring, deployments and operational documentation.</p></article></main></body></html>".b
      stub_request(:get, target_url).to_return(
        status: 200,
        headers: { "Content-Type" => "application/octet-stream; charset=ISO-8859-1" },
        body: html
      )

      result = fetch

      expect(%i[verified degraded]).to include(result.status)
      expect(result.text).to include("café engineer")
    end

    it "marks HTTP 206 partial content as degraded rather than fully verified" do
      stub_request(:get, target_url).to_return(
        status: 206,
        headers: { "Content-Type" => "text/html", "Content-Range" => "bytes 0-499/1500" },
        body: "<html><body><main><article><h1>Platform engineer</h1>" \
              "<p>Build reliable services and maintain production systems for teams.</p>" \
              "<p>Own monitoring, deployments and documentation.</p></article></main></body></html>"
      )

      result = fetch

      expect(result.status).to eq(:degraded)
      expect(result.truncated).to be(true)
    end

    it "captures Retry-After so callers can avoid retrying a rate-limited host too early" do
      stub_request(:get, target_url).to_return(
        status: 429,
        headers: { "Retry-After" => "120" },
        body: "Too many requests"
      )

      result = fetch

      expect(result.status).to eq(:error)
      expect(result.retry_after).to eq(120)
      expect(result).not_to be_captcha_detected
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

      it "does not label a response truncated solely because its size equals the limit" do
        exact_body = "x" * described_class::MAX_BYTES
        stub_request(:get, target_url).to_return(
          status: 200,
          headers: { "Content-Type" => "text/plain" },
          body: exact_body
        )

        result = fetch

        expect(result.truncated).to be(false)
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

    context "when a page uses client-side navigation or a temporary loader" do
      let(:sleeper) do
        Class.new do
          def sleep(_duration); end
        end.new
      end
      let(:final_page) do
        "<html><body><main><article><h1>Senior Rails engineer</h1>" \
          "<p>Build and maintain reliable backend services for product teams.</p>" \
          "<p>Own production monitoring, deployments and incident response.</p>" \
          "</article></main></body></html>"
      end
      let(:loading_page) do
        '<html><body><div class="page-loader" aria-busy="true">Loading...</div></body></html>'
      end

      it "follows a chain longer than the previous three-redirect limit" do
        current_url = target_url
        5.times do |index|
          next_url = "https://example.com/redirect-hop/#{index + 1}"
          stub_request(:get, current_url).to_return(status: 302, headers: { "Location" => next_url })
          current_url = next_url
        end
        stub_request(:get, current_url).to_return(status: 200, body: final_page)

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.text).to include("senior rails engineer")
        expect(a_request(:get, current_url)).to have_been_made.once
      end

      it "stops a redirect loop before requesting an already visited URL again" do
        loop_url = "https://example.com/redirect-loop"
        stub_request(:get, target_url).to_return(status: 302, headers: { "Location" => loop_url })
        stub_request(:get, loop_url).to_return(status: 302, headers: { "Location" => target_url })

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.status).to eq(:error)
        expect(a_request(:get, target_url)).to have_been_made.once
        expect(a_request(:get, loop_url)).to have_been_made.once
      end

      it "retries transient connection and DNS failures before returning a fetch error" do
        stub_request(:get, target_url).to_raise(SocketError.new("Temporary name resolution failure"))
                                      .then.to_return(status: 200, body: final_page)
        expect(sleeper).to receive(:sleep).with(0.5)

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.text).to include("senior rails engineer")
        expect(a_request(:get, target_url)).to have_been_made.twice
      end

      it "stops retrying a connection failure after the configured number of attempts" do
        stub_request(:get, target_url).to_raise(SocketError.new("Name resolution failed"))
        expect(sleeper).to receive(:sleep).with(0.5).ordered
        expect(sleeper).to receive(:sleep).with(1.0).ordered

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.status).to eq(:error)
        expect(result).not_to be_permanent
        expect(a_request(:get, target_url)).to have_been_made.times(3)
      end

      it "retries an empty successful response even when Content-Type is omitted" do
        stub_request(:get, target_url).to_return(
          { status: 200, body: "" },
          { status: 200, body: final_page }
        )
        expect(sleeper).to receive(:sleep).with(0.5)

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.text).to include("senior rails engineer")
      end

      it "follows a meta refresh after its declared short delay" do
        redirect_page = '<html><head><meta http-equiv="refresh" content="1.25;url=/jobs/42"></head>' \
                        "<body>Redirecting...</body></html>"
        stub_request(:get, target_url).to_return(
          status: 200,
          headers: { "Content-Type" => "text/html" },
          body: redirect_page
        )
        stub_request(:get, "https://example.com/jobs/42").to_return(status: 200, body: final_page)
        expect(sleeper).to receive(:sleep).with(1.25)

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.text).to include("senior rails engineer")
        expect(a_request(:get, "https://example.com/jobs/42").with(headers: { "Referer" => target_url }))
          .to have_been_made.once
      end

      it "follows the HTTP Refresh header" do
        stub_request(:get, target_url).to_return(
          status: 200,
          headers: { "Refresh" => "0; url=/jobs/header-redirect" },
          body: "Redirecting..."
        )
        stub_request(:get, "https://example.com/jobs/header-redirect").to_return(status: 200, body: final_page)

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.text).to include("senior rails engineer")
      end

      it "follows a JavaScript location redirect only from a loading shell" do
        redirect_page = '<html><body><div class="loader">Redirecting...</div>' \
                        '<script>window.location.href = "/jobs/javascript-redirect";</script></body></html>'
        stub_request(:get, target_url).to_return(status: 200, body: redirect_page)
        stub_request(:get, "https://example.com/jobs/javascript-redirect").to_return(status: 200, body: final_page)

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.text).to include("senior rails engineer")
        expect(a_request(:get, "https://example.com/jobs/javascript-redirect")).to have_been_made.once
      end

      it "retries a loader-only page with no-cache headers until the server returns content" do
        stub_request(:get, target_url).to_return(
          { status: 200, headers: { "Content-Type" => "text/html" }, body: loading_page },
          { status: 200, headers: { "Content-Type" => "text/html" }, body: loading_page },
          { status: 200, headers: { "Content-Type" => "text/html" }, body: final_page }
        )
        expect(sleeper).to receive(:sleep).with(0.5).ordered
        expect(sleeper).to receive(:sleep).with(1.0).ordered

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.text).to include("senior rails engineer")
        expect(a_request(:get, target_url).with(headers: { "Cache-Control" => "no-cache" })).to have_been_made.twice
      end

      it "returns a retryable fetch error when the loader never resolves" do
        stub_request(:get, target_url).to_return(
          status: 200,
          headers: { "Content-Type" => "text/html" },
          body: loading_page
        )
        expect(sleeper).to receive(:sleep).with(0.5).ordered
        expect(sleeper).to receive(:sleep).with(1.0).ordered

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.status).to eq(:error)
        expect(result.status_code).to eq(200)
        expect(result).not_to be_permanent
        expect(a_request(:get, target_url)).to have_been_made.times(3)
      end

      it "reuses cookies issued by an HTTP redirect on the same host" do
        redirected_url = "https://example.com/jobs/session"
        stub_request(:get, target_url).to_return(
          status: 302,
          headers: { "Location" => redirected_url, "Set-Cookie" => "session=abc123; Path=/; HttpOnly" }
        )
        stub_request(:get, redirected_url).with(headers: { "Cookie" => "session=abc123" })
                                          .to_return(status: 200, body: final_page)

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result.text).to include("senior rails engineer")
        expect(a_request(:get, redirected_url).with(headers: { "Cookie" => "session=abc123" })).to have_been_made.once
      end

      it "rejects a JavaScript redirect to a private destination before requesting it" do
        redirect_page = '<html><body><div class="loader">Loading...</div>' \
                        '<script>window.location = "http://127.0.0.1/admin";</script></body></html>'
        stub_request(:get, target_url).to_return(status: 200, body: redirect_page)

        result = described_class.new(target_url, sleeper: sleeper).fetch

        expect(result).to be_permanent
        expect(a_request(:get, "http://127.0.0.1/admin")).not_to have_been_made
      end
    end

    it "uses HTTParty response streaming with bounded network retries and manual redirects" do
      stub_request(:get, target_url).to_return(status: 200, body: "C# id_rsa api_key")
      expect(Results::TorHttpClient).to receive(:get).with(
        URI.parse(target_url),
        hash_including(
          max_retries: described_class::HTTP_MAX_RETRIES,
          stream_body: true,
          follow_redirects: false
        )
      ).and_call_original

      fetch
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
