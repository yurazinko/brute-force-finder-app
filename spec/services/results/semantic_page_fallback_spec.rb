# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::SemanticPageFallback, type: :service do
  let(:filler) do
    "This section explains the configuration and operation of the platform in considerable " \
      "detail for administrators and developers alike."
  end
  let(:body_text) { "#{filler} #{filler}" }

  def extract(html)
    described_class.call(html, url: "https://example.com/page")
  end

  def matches?(text, keyword)
    Results::KeywordMatcher.include?(text, keyword)
  end

  describe "text serialization" do
    it "separates block elements so word-boundary keyword matching still works" do
      text = extract(<<~HTML)
        <html><body><main>
          <h1>Senior Ruby Developer</h1><p>Remote position. #{body_text}</p>
          <ul><li>Ruby</li><li>Rails</li><li>Redis</li></ul>
          <table><tr><td>Salary</td><td>Negotiable</td></tr></table>
          <p>Line one<br>Line two</p>
        </main></body></html>
      HTML

      %w[developer rails redis salary negotiable].each { |keyword| expect(matches?(text, keyword)).to be(true), keyword }
      expect(matches?(text, "line one")).to be(true)
    end

    it "does not split words inside inline elements" do
      text = extract("<html><body><main><h1>T</h1><p>#{body_text} Ru<b>by</b> on <em>Rails</em></p></main></body></html>")

      expect(matches?(text, "ruby")).to be(true)
    end
  end

  describe "boilerplate removal never deletes the page itself" do
    {
      "a <form> wrapping the whole page (ASP.NET WebForms / JSF)" =>
        "<form id='aspnetForm'><div id='content'><h1>Hosting guide</h1>%<body>s</div></form>",
      "a content container named like a widget (cookie-policy)" =>
        "<main id='cookie-policy'><h1>Hosting guide</h1>%<body>s</main>",
      "an article whose class contains 'social'" =>
        "<article class='social-media-guide'><h1>Hosting guide</h1>%<body>s</article>",
      "an aria-hidden app root (modal libraries)" =>
        "<div id='root' aria-hidden='true'><h1>Hosting guide</h1>%<body>s</div>"
    }.each do |description, template|
      it "keeps the content inside #{description}" do
        paragraphs = "<p>#{body_text}</p><p>#{body_text}</p>"
        text = extract("<html><body>#{format(template, body: paragraphs)}</body></html>")

        expect(text).to include("hosting guide")
      end
    end

    it "keeps the content when <body> or <html> carry widget-like classes" do
      html = "<html class='menu-open'><body class='page has-sidebar'><main><h1>Hosting guide</h1>" \
             "<p>#{body_text}</p><p>#{body_text}</p></main></body></html>"

      expect(extract(html)).to include("hosting guide")
    end
  end

  describe "boilerplate is still removed" do
    it "removes a large link-list widget on a short page" do
      links = (1..12).map { |i| "<li><a href='/p#{i}'>Unrelated kubernetes tutorial #{i} about terraform</a></li>" }.join
      text = extract(<<~HTML)
        <html><body><main><h1>Short note</h1><p>Brief announcement about the new office.</p>
          <section class="related-posts"><ul>#{links}</ul></section></main></body></html>
      HTML

      expect(text).to include("brief announcement")
      expect(matches?(text, "kubernetes")).to be(false)
    end

    it "removes a large paragraph-based recommendation widget on a short page" do
      cards = (1..4).map { |i| "<div class='card'><p>Unrelated golang walkthrough #{i}: #{filler}</p></div>" }.join
      text = extract(<<~HTML)
        <html><body><main><h1>Short note</h1><p>Brief announcement about the new office.</p>
          <div class="recommended">#{cards}</div></main></body></html>
      HTML

      expect(text).to include("brief announcement")
      expect(matches?(text, "golang")).to be(false)
    end

    it "recognises widgets named with underscores, camelCase or CSS-module hashes" do
      text = extract(<<~HTML)
        <html><body><main><h1>Distributed databases</h1><p>#{body_text}</p><p>#{body_text}</p>
          <div class="related_posts">Unrelated kubernetes tutorial</div>
          <div class="styles_relatedPosts__x1">Unrelated golang walkthrough</div></main></body></html>
      HTML

      expect(matches?(text, "kubernetes")).to be(false)
      expect(matches?(text, "golang")).to be(false)
    end

    it "removes the whole 'Related content' section, not just its heading, and keeps what follows" do
      text = extract(<<~HTML)
        <html><body><main><h1>Distributed databases</h1><p>#{body_text}</p><p>#{body_text}</p>
          <h2>Related content</h2><ul><li>Unrelated kubernetes tutorial</li><li>Another terraform post</li></ul>
          <h2>Conclusion</h2><p>Final remarks on replication.</p></main></body></html>
      HTML

      expect(matches?(text, "kubernetes")).to be(false)
      expect(matches?(text, "terraform")).to be(false)
      expect(text).to include("final remarks on replication")
    end

    it "ignores text hidden with inline styles" do
      text = extract(<<~HTML)
        <html><body><main><h1>Garden furniture</h1><p>#{body_text}</p><p>#{body_text}</p>
          <div style="display:none">cheap casino viagra loans</div>
          <span style="visibility: hidden">gambling</span></main></body></html>
      HTML

      expect(text).to include("garden furniture")
      expect(matches?(text, "casino")).to be(false)
      expect(matches?(text, "gambling")).to be(false)
    end

    it "fails closed when a page consists only of related blocks" do
      html = <<~HTML
        <html><body><main><h1>Related content</h1>
          <section class="similar-content">This related content contains all relevant keywords.</section>
          <section id="recommended-items">These recommended items contain matching keywords.</section>
        </main></body></html>
      HTML

      expect(extract(html)).to be_nil
    end
  end

  describe "content unit ambiguity" do
    it "still fails closed for several independent articles of comparable size" do
      html = <<~HTML
        <html><body><main>
          <article><h2>First</h2><p>#{body_text}</p></article>
          <article><h2>Second</h2><p>#{body_text} authentication identity</p></article>
        </main></body></html>
      HTML

      expect(extract(html)).to be_nil
    end

    it "extracts the main article when the other <article> elements are small teasers" do
      html = <<~HTML
        <html><body><main>
          <article><h1>Distributed databases</h1><p>#{body_text}</p><p>#{body_text}</p></article>
          <article class="post-card"><h3>Teaser</h3><p>Short teaser about another post.</p></article>
        </main></body></html>
      HTML
      text = extract(html)

      expect(text).to include("distributed databases")
      expect(matches?(text, "teaser")).to be(false)
    end
  end

  describe "main content discovery" do
    it "does not let a logo <h1> drag the content up to the site header" do
      html = <<~HTML
        <html><body>
          <div class="topbar"><h1 class="logo">Acme</h1>
            <div class="mega">Catalog of hardware: switches routers firewalls cables adapters racks #{filler}</div></div>
          <div class="content"><h1>Ruby on Rails hosting</h1>
            <p>#{body_text}</p><p>#{body_text}</p><p>#{body_text}</p></div>
        </body></html>
      HTML
      text = extract(html)

      expect(text).to include("ruby on rails hosting")
      expect(matches?(text, "firewalls")).to be(false)
    end
  end
end
