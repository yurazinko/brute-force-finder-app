# frozen_string_literal: true

require "nokogiri"

module Results
  # Conservative, domain-agnostic fallback for pages Nokodown could not parse.
  # Content discovery starts at body and scores every descendant subtree;
  # semantic landmarks are not required to locate the main text.
  class SemanticPageFallback
    RELATED_HEADING = /
      \A(?:
        related\ content|related\ items|
        recommended(?:\ items|\ resources|\ products)?|similar\ (?:content|items|resources)
      )\z
    /ix

    BOILERPLATE_SELECTORS = [
      "script", "style", "noscript", "svg", "nav", "footer", "aside", "form",
      "iframe", "object", "embed", "button", "[role='navigation']",
      "[role='complementary']", "[aria-hidden='true']", "[hidden]", "[inert]",
      "body > header", "body > [role='banner']"
    ].freeze

    BOILERPLATE_CLASS_OR_ID = Regexp.union(
      /\b(?:similar|related|recommend(?:ed|ation|ations)?|suggest(?:ed|ion|ions)?|popular|trending)\b/i,
      /\b(?:side[\s_-]*bar|navigation|breadcrumb|pagination|comments?|share|advert(?:isement)?)\b/i,
      /\b(?:promo(?:tion)?|newsletter|cookie|consent|social|menus?|widgets?|carousels?)\b/i,
      /\b(?:sponsored|subscribe|modals?|popups?|overlays?|toolbars?)\b/i,
      /\b(?:table[\s_-]*of[\s_-]*contents|you[\s_-]*may[\s_-]*like)\b/i,
      /\b(?:more|other)[\s_-]+(?:from|stories|articles|items|products|posts|content)\b/i
    )

    def self.call(html, url: nil)
      new(html, url: url).call
    end

    def initialize(html, url: nil)
      @html = html.to_s
      @url = url
    end

    def call
      document = Nokogiri::HTML5(@html)
      remove_boilerplate!(document)

      candidate = content_candidate(document)
      return unless candidate

      text = normalize_text(candidate.text)
      text.presence
    rescue LoadError, StandardError => e
      Rails.logger.warn("[SemanticPageFallback] Extraction failed for #{@url}: #{e.class}: #{e.message}")
      nil
    end

    private

    def remove_boilerplate!(document)
      document.css(BOILERPLATE_SELECTORS.join(", ")).remove
      remove_boilerplate_headings(document)
      remove_boilerplate_identifiers(document)
    end

    def remove_boilerplate_headings(document)
      document.css("h1, h2, h3, h4, h5, h6").each do |heading|
        heading.remove if heading.text.to_s.strip.match?(RELATED_HEADING)
      end
    end

    def remove_boilerplate_identifiers(document)
      document.css("[id], [class], [data-testid], [aria-label]").each do |node|
        node.remove if boilerplate_identifier?(node)
      end
    end

    def boilerplate_identifier?(node)
      identifier = [node["id"], node["class"], node["data-testid"], node["aria-label"]]
                   .compact.join(" ")
      identifier.match?(BOILERPLATE_CLASS_OR_ID)
    end

    def content_candidate(document)
      root = document.at_css("body")
      return unless root
      return if multiple_content_units?(root)

      DomTextScorer.call(root)
    end

    def multiple_content_units?(candidate)
      candidate.css("article").length > 1 ||
        candidate.css("[itemprop='itemListElement']").length > 1
    end

    def normalize_text(value)
      KeywordMatcher.normalize(value)
    end
  end
end
