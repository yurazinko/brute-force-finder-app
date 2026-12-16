# frozen_string_literal: true

require "rails_helper"
require "nokodown"

RSpec.describe Results::MainContentExtractor, type: :service do
  let(:url) { "https://example.com/resource" }

  describe ".call" do
    context "when Nokodown identifies a single article" do
      let(:html) do
        <<~HTML
          <!doctype html>
          <html>
            <body>
              <header><nav>Navigation with unrelated terms and links</nav></header>
              <aside class="related-content">
                Related content containing keywords that do not describe this page.
              </aside>
              <main>
                <article>
                  <h1>Distributed systems architecture</h1>
                  <p>Design resilient services with clear ownership boundaries and
                  predictable communication between independently deployed components.</p>
                  <p>Document failure handling, observability, deployment strategies,
                  operational constraints and recovery procedures.</p>
                </article>
              </main>
              <footer>Footer navigation and unrelated keywords</footer>
            </body>
          </html>
        HTML
      end

      before do
        allow(Nokodown).to receive(:extract).and_return(
          double(mode: :article, markdown: <<~MARKDOWN)
            # Distributed systems architecture

            Design resilient services with clear ownership boundaries and predictable
            communication between independently deployed components.

            Document failure handling, observability, deployment strategies,
            operational constraints and recovery procedures.
          MARKDOWN
        )
      end

      it "returns the extracted article as primary content" do
        extraction = described_class.call(html, url: url)

        expect(extraction).to be_primary
        expect(extraction.source).to eq(:nokodown)
        expect(extraction.mode).to eq(:article)
        expect(extraction.text).to include("design resilient services")
        expect(extraction.text).not_to include("related content")
        expect(extraction.text).not_to include("footer navigation")
      end
    end

    context "when Nokodown identifies a page rather than a single article" do
      it "trusts the cleaned page content for listings and other non-article layouts" do
        markdown = <<~MARKDOWN
          # Product catalogue

          Industrial sensor A measures temperature and pressure in manufacturing
          environments with a calibrated digital interface.

          Industrial sensor B measures vibration and rotational speed in machinery
          with a calibrated digital interface.
        MARKDOWN
        allow(Nokodown).to receive(:extract).and_return(double(mode: :page, markdown: markdown))

        extraction = described_class.call("<html><body><main>content</main></body></html>", url: url)

        expect(extraction).to be_primary
        expect(extraction.source).to eq(:nokodown)
        expect(extraction.mode).to eq(:page)
        expect(extraction.text).to include("product catalogue")
        expect(extraction.text).to include("industrial sensor a")
        expect(extraction.text).to include("industrial sensor b")
      end

      it "also supports documentation and service pages" do
        markdown = <<~MARKDOWN
          # API reference

          Authentication uses short-lived access tokens and refresh tokens. Clients
          must send the access token in the authorization header for protected calls.

          Rate limits are applied per account and reset at the documented interval.
        MARKDOWN
        allow(Nokodown).to receive(:extract).and_return(double(mode: :page, markdown: markdown))

        extraction = described_class.call("<html><body><main>docs</main></body></html>", url: url)

        expect(extraction).to be_primary
        expect(extraction.mode).to eq(:page)
        expect(extraction.text).to include("authentication uses short-lived access tokens")
      end
    end

    context "when using Nokodown's real boilerplate removal" do
      it "excludes generic recommendation widgets from a non-job page" do
        html = <<~HTML
          <!doctype html>
          <html><body>
            <main>
              <section class="product-content">
                <h1>Industrial pressure monitoring system</h1>
                <p>The monitoring system measures pressure changes across connected
                pipelines and records calibrated readings for operational analysis.</p>
                <p>Operators can configure sampling intervals, export measurement
                histories and inspect alerts through the device management interface.</p>
              </section>
              <section class="related-products">
                <h2>Related products</h2>
                <p>Quantum processor Ruby Rails Kubernetes PostgreSQL distributed systems
                are mentioned only by this recommendation widget.</p>
              </section>
            </main>
          </body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_primary
        expect(extraction.text).to include("measures pressure changes across connected pipelines")
        expect(extraction.text).not_to include("quantum processor")
        expect(extraction.text).not_to include("kubernetes")
      end
    end

    context "when Nokodown cannot extract content and the generic fallback is used" do
      before do
        allow(Nokodown).to receive(:extract).and_raise(StandardError, "parser failure")
      end

      it "uses a generic main region and removes related content, navigation and footer" do
        html = <<~HTML
          <html><body>
            <header><nav>Unrelated navigation words and links</nav></header>
            <aside class="related-content">
              Related resources with unrelated keywords that should not be evaluated.
            </aside>
            <main id="main-content">
              <h1>Distributed database documentation</h1>
              <p>Configure replication between independent nodes and monitor consistency
              through the operational dashboard and diagnostic endpoints.</p>
              <p>Recovery procedures define failover behavior, restore checkpoints,
              transaction replay and verification of recovered data.</p>
              <section class="recommended-resources">
                Recommended resources with unrelated keywords that should be ignored.
              </section>
            </main>
            <footer>Footer text with unrelated keywords</footer>
          </body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.source).to eq(:semantic_fallback)
        expect(extraction.text).to include("configure replication between independent nodes")
        expect(extraction.text).not_to include("related resources")
        expect(extraction.text).not_to include("recommended resources")
        expect(extraction.text).not_to include("footer text")
      end

      it "does not let matching keywords in a recommendation widget verify unrelated main content" do
        html = <<~HTML
          <html><body><main>
            <article>
              <h1>Oceanographic research overview</h1>
              <p>Researchers monitor coastal ecosystems using calibrated instruments and
              repeatable sampling protocols across seasonal observation periods.</p>
              <p>The collected measurements are validated, catalogued and compared with
              historical records before publication in the research archive.</p>
            </article>
            <section class="related-results">
              Quantum processor Ruby Rails Kubernetes PostgreSQL distributed systems
              matching phrase only present in this recommended resource widget.
            </section>
          </main></body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("monitor coastal ecosystems")
        expect(extraction.text).not_to include("quantum processor")
        expect(extraction.text).not_to include("kubernetes")
      end

      it "supports generic product descriptions without product-specific selectors" do
        html = <<~HTML
          <html><body>
            <div itemprop="description">
              <h1>Precision measurement instrument</h1>
              <p>This instrument records pressure, temperature and flow rate with
              configurable sampling intervals and calibrated measurement ranges.</p>
            </div>
            <div class="related-products">
              Related products contain different features and specifications.
            </div>
          </body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("records pressure, temperature and flow rate")
        expect(extraction.text).not_to include("related products")
      end

      it "supports generic article markup" do
        html = <<~HTML
          <html><body>
            <article>
              <h1>Understanding distributed storage</h1>
              <p>Distributed storage systems replicate data across multiple nodes to
              improve availability and tolerate individual machine failures.</p>
              <p>Consistency models describe how clients observe updates across the
              cluster and what guarantees are available during network partitions.</p>
            </article>
          </body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("replicate data across multiple nodes")
      end

      it "selects the text-heavy article over a broad main wrapper with linked secondary content" do
        html = <<~HTML
          <html><body><main>
            <article>
              <h1>Distributed storage architecture</h1>
              <p>Distributed storage systems replicate application data across independent
              nodes to improve availability while tolerating individual machine failures.</p>
              <p>Consistency models define how clients observe updates across the cluster
              and explain the guarantees available during network partitions.</p>
              <p>Operators monitor replication lag, repair unavailable replicas and verify
              recovery procedures before returning services to normal operation.</p>
            </article>
            <div class="secondary-column">
              <a href="/one">A long reference link about unrelated authentication systems and identity management</a>
              <a href="/two">Another long reference link about unrelated analytics products and reporting platforms</a>
              <a href="/three">A third reference link about unrelated storage vendors and cloud infrastructure</a>
            </div>
          </main></body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("replicate application data across independent nodes")
        expect(extraction.text).not_to include("unrelated authentication systems")
        expect(extraction.text).not_to include("storage vendors")
      end

      it "bubbles nested text metrics upward and chooses the most focused substantial container" do
        html = <<~HTML
          <html><body><main>
            <div class="page-context">Section index and article reference.</div>
            <div class="page-shell">
              <section class="document-region">
                <div class="document-copy">
                  <h1>Operational recovery procedures</h1>
                  <p>Recovery begins by identifying the failed component and preserving
                  the available diagnostic information for later investigation.</p>
                  <p>Operators restore the latest consistent checkpoint, replay valid
                  transactions and verify dependencies before reopening traffic.</p>
                  <p>Monitoring remains enabled throughout recovery so incomplete state
                  transitions and repeated failures are detected immediately.</p>
                </div>
              </section>
            </div>
          </main></body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("restore the latest consistent checkpoint")
        expect(extraction.text).to include("monitoring remains enabled throughout recovery")
        expect(extraction.text).not_to include("section index")
      end

      it "keeps the page heading when a nested text block omits it" do
        html = <<~HTML
          <html><body><main>
            <article>
              <h1>Distributed storage design</h1>
              <div class="article-copy">
                <p>Distributed storage systems preserve application data across independent
                nodes and maintain availability when individual machines become unavailable.</p>
                <p>Replication policies define consistency guarantees, recovery checkpoints
                and the process for restoring service after a network partition.</p>
              </div>
            </article>
          </main></body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("distributed storage design")
        expect(extraction.text).to include("replication policies define consistency guarantees")
      end

      it "uses the same page-level link penalty for every nested subtree" do
        html = <<~HTML
          <html><body>
            <div class="layout-3">
              <p>Read the detailed description of the storage architecture, including
              the consistency model and the recovery process used by the platform.
              <a href="/guide">A very long linked guide description that must not
              become the selected content merely because the anchor is a deep subtree.</a>
              The remaining text explains how operators validate restored replicas.</p>
            </div>
          </body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("read the detailed description")
        expect(extraction.text).to include("operators validate restored replicas")
      end

      it "discovers the dominant subtree without semantic or content-specific selectors" do
        html = <<~HTML
          <html><body>
            <div id="layout-17">
              <div class="region-a">
                <div class="panel-4">
                  <h1>Distributed storage architecture</h1>
                  <div class="copy-9">
                    <p>Distributed storage systems replicate application data across
                    independent nodes to improve availability while tolerating machine failures.</p>
                    <p>Consistency models define how clients observe updates and explain
                    guarantees available during network partitions and partial outages.</p>
                    <p>Operators monitor replication lag, repair unavailable replicas and
                    verify recovery procedures before restoring normal service.</p>
                  </div>
                </div>
              </div>
              <div id="region-22">
                <a href="/one">Unrelated authentication platforms and identity management</a>
                <a href="/two">Unrelated analytics products and reporting infrastructure</a>
              </div>
            </div>
          </body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("distributed storage architecture")
        expect(extraction.text).to include("replicate application data across")
        expect(extraction.text).not_to include("unrelated authentication platforms")
        expect(extraction.text).not_to include("analytics products")
        expect(Results::SemanticPageFallback.const_defined?(:CANDIDATE_SELECTORS, false)).to be(false)
        expect(Results::SemanticPageFallback::BOILERPLATE_CLASS_OR_ID).not_to match("job-description")
      end

      it "fails closed when the only matching text is in related blocks or page chrome" do
        html = <<~HTML
          <html><body>
            <header>Navigation with relevant keywords</header>
            <nav>Menu with relevant keywords</nav>
            <main>
              <h1>Related content</h1>
              <section class="similar-content">
                This related content contains all relevant keywords but is not the page content.
              </section>
              <section id="recommended-items">
                These recommended items contain additional matching keywords.
              </section>
            </main>
            <footer>Footer with relevant keywords</footer>
          </body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_failed
        expect(extraction.text).to be_empty
      end

      it "rejects ambiguous pages containing multiple independent articles" do
        html = <<~HTML
          <html><body><main>
            <article>
              <h2>First resource</h2>
              <p>First independent resource explains storage, indexing and distributed
              replication for large datasets across several servers.</p>
            </article>
            <article>
              <h2>Second resource</h2>
              <p>Second independent resource explains authentication, authorization and
              identity management for applications across several environments.</p>
            </article>
          </main></body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_failed
        expect(extraction.text).to be_empty
      end

      it "accepts a dominant generic subtree without semantic content markup" do
        html = <<~HTML
          <html><body>
            <div id="x-184" class="box-2">
              <p>This page has no main, article, itemprop or ARIA landmark. Its nested
              text is nevertheless concentrated in one coherent subtree, so structural
              scoring can identify it without relying on a predefined selector.</p>
              <p>The extractor should retain this content instead of failing merely
              because the document uses arbitrary element names and class attributes.</p>
            </div>
          </body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("text is nevertheless concentrated")
        expect(extraction.text).to include("arbitrary element names")
      end

      it "accepts short directory-style content instead of applying an arbitrary text-length threshold" do
        html = "<html><body><main><ul><li><a href='/config'>config.yml</a></li></ul></main></body></html>"
        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("config.yml")
      end

      it "accepts a semantic content region dominated by links when it is a directory listing" do
        html = <<~HTML
          <html><body><main>
            <a href="/one">First resource with a long description of distributed storage systems</a>
            <a href="/two">Second resource with a long description of distributed identity systems</a>
          </main></body></html>
        HTML

        extraction = described_class.call(html, url: url)

        expect(extraction).to be_degraded
        expect(extraction.text).to include("first resource")
      end
    end

    context "when normalizing extracted Markdown" do
      it "preserves punctuation-bearing identifiers and hashtags" do
        allow(Nokodown).to receive(:extract).and_return(
          double(mode: :page, markdown: "C# developer\nid_rsa api_key node_modules #hashtag")
        )

        extraction = described_class.call("<html><body><main>content</main></body></html>", url: url)

        expect(extraction.text).to include("c#", "id_rsa", "api_key", "node_modules", "#hashtag")
      end
    end

    context "when Nokodown returns a full-document or empty mode" do
      it "does not treat full-document text as primary content" do
        allow(Nokodown).to receive(:extract).and_return(
          double(mode: :full, markdown: "Navigation and page text that should not be trusted as main content")
        )

        extraction = described_class.call(
          "<html><body><main><p>Too little text</p></main></body></html>",
          url: url
        )

        expect(extraction).to be_degraded
        expect(extraction.text).to eq("too little text")
      end

      it "fails when Nokodown returns no content" do
        allow(Nokodown).to receive(:extract).and_return(double(mode: :none, markdown: ""))

        extraction = described_class.call("<html><body></body></html>", url: url)

        expect(extraction).to be_failed
      end

      it "fails closed when the semantic fallback itself raises" do
        allow(Nokodown).to receive(:extract).and_return(double(mode: :full, markdown: ""))
        allow(Results::SemanticPageFallback).to receive(:call).and_raise(StandardError, "fallback parser failure")

        expect(Rails.logger).to receive(:warn).with(/fallback parser failure/)

        extraction = described_class.call("<html><body><main>content</main></body></html>", url: url)

        expect(extraction).to be_failed
        expect(extraction.text).to be_empty
      end
    end
  end
end
