# frozen_string_literal: true

require "nokogiri"

module Results
  # Conservative, domain-agnostic fallback for pages Nokodown could not parse.
  # Content discovery starts at body and scores every descendant subtree;
  # semantic landmarks are not required to locate the main text.
  #
  # Three rules keep the fallback from throwing the page away or polluting it:
  #   * Boilerplate heuristics never remove a node that *is* the page: one that holds
  #     the dominant share of its text and carries its headline/paragraphs. A class such
  #     as `has-sidebar` or `cookie-policy` on a content wrapper (or a <form> around the
  #     whole page) must not delete the content. A large related-posts widget on a short
  #     page is still removed: it dominates the text but does not carry the headline.
  #   * Related/recommended headings remove the section they introduce, not just the
  #     heading text.
  #   * Text is serialized with whitespace at block boundaries so the word-boundary
  #     KeywordMatcher sees "Developer" and "Remote" instead of "DeveloperRemote".
  class SemanticPageFallback
    RELATED_HEADING = /
      \A(?:
        related\ content|related\ items|
        recommended(?:\ items|\ resources|\ products)?|similar\ (?:content|items|resources)
      )\z
    /ix

    # Never page content, regardless of how much text they hold.
    BOILERPLATE_SELECTORS = [
      "script", "style", "noscript", "template", "svg", "nav", "footer", "aside",
      "iframe", "object", "embed", "button", "[role='navigation']",
      "[role='complementary']", "[hidden]", "[inert]",
      "body > header", "body > [role='banner']"
    ].freeze

    # Usually chrome, but legacy frameworks (ASP.NET WebForms, JSF) wrap the whole
    # page in a <form>, and modal libraries put aria-hidden on the app root.
    # Removed only when they do not hold the dominant share of the page's text.
    GUARDED_SELECTORS = ["form", "[aria-hidden='true']"].freeze

    HIDDEN_STYLE = /(?:\A|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\b/i

    BOILERPLATE_CLASS_OR_ID = Regexp.union(
      /\b(?:similar|related|recommend(?:ed|ation|ations)?|suggest(?:ed|ion|ions)?|popular|trending)\b/i,
      /\b(?:side[\s_-]*bar|navigation|breadcrumb|pagination|comments?|share|advert(?:isement)?)\b/i,
      /\b(?:promo(?:tion)?|newsletter|cookie|consent|social|menus?|widgets?|carousels?)\b/i,
      /\b(?:sponsored|subscribe|modals?|popups?|overlays?|toolbars?)\b/i,
      /\b(?:table[\s_-]*of[\s_-]*contents|you[\s_-]*may[\s_-]*like)\b/i,
      /\b(?:more|other)[\s_-]+(?:from|stories|articles|items|products|posts|content)\b/i
    )

    # A node can only be "the page" (and so exempt from boilerplate removal) when it holds
    # at least this share of the page's text and carries its content (see page_content?).
    DOMINANT_RATIO = 0.6
    LINK_HEAVY_RATIO = 0.5
    # An <article>/list item smaller than this share of the largest one is a teaser,
    # not an independent content unit.
    MIN_UNIT_RATIO = 0.2
    UNIT_SELECTORS = ["article", "[itemprop='itemListElement']"].freeze

    BLOCK_TAGS = %w[
      address article aside blockquote body br caption dd details dialog div dl dt
      fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hr li main nav
      ol option p pre section summary table tbody td tfoot th thead tr ul
    ].to_set.freeze

    def self.call(html, url: nil)
      new(html, url: url).call
    end

    Measure = Struct.new(:text, :links, :paragraphs, :h1s, keyword_init: true)

    def initialize(html, url: nil)
      @html = html.to_s
      @url = url
      @metrics = NodeMetrics.new
    end

    def call
      document = Nokogiri::HTML5(@html)
      remove_boilerplate!(document)

      candidate = content_candidate(document)
      return unless candidate

      text = normalize_text(readable_text(candidate))
      text.presence
    rescue LoadError, StandardError => e
      Rails.logger.warn("[SemanticPageFallback] Extraction failed for #{@url}: #{e.class}: #{e.message}")
      nil
    end

    private

    def remove_boilerplate!(document)
      document.css(BOILERPLATE_SELECTORS.join(", ")).remove
      remove_hidden_by_style(document)
      @metrics.measure_page(document)
      remove_guarded(document)
      remove_boilerplate_identifiers(document)
      remove_boilerplate_headings(document)
    end

    def remove_hidden_by_style(document)
      document.css("[style]").each do |node|
        node.remove if node["style"].to_s.match?(HIDDEN_STYLE) && !page_root?(node)
      end
    end

    def page_root?(node)
      %w[html body].include?(node.name)
    end

    def remove_guarded(document)
      document.css(GUARDED_SELECTORS.join(", ")).each do |node|
        node.remove unless @metrics.page_content_wrapper?(node)
      end
    end

    # "Related content" removes the section the heading introduces: the following
    # siblings up to the next heading of the same or a higher level. Removing only
    # the heading text would leave the unrelated items in the evaluated content.
    def remove_boilerplate_headings(document)
      document.css("h1, h2, h3, h4, h5, h6").each do |heading|
        next unless heading.text.to_s.strip.match?(RELATED_HEADING)

        remove_following_section(heading)
        heading.remove
      end
    end

    def remove_following_section(heading)
      level = heading.name[1].to_i
      sibling = heading.next_sibling
      while sibling
        following = sibling.next_sibling
        break if sibling.element? && sibling.name.match?(/\Ah[1-6]\z/) && sibling.name[1].to_i <= level

        sibling.remove
        sibling = following
      end
    end

    def remove_boilerplate_identifiers(document)
      document.css("[id], [class], [data-testid], [aria-label]").each do |node|
        next if page_root?(node)

        node.remove if boilerplate_identifier?(node) && !@metrics.page_content_wrapper?(node)
      end
    end

    # Split camelCase and underscores so `relatedPosts`, `related_posts` and CSS-module
    # names such as `styles_relatedPosts__x1` are recognised like `related-posts`.
    def boilerplate_identifier?(node)
      identifier = [node["id"], node["class"], node["data-testid"], node["aria-label"]]
                   .compact.join(" ")
                   .gsub(/([a-z0-9])([A-Z])/, '\1 \2')
                   .tr("_", " ")
      identifier.match?(BOILERPLATE_CLASS_OR_ID)
    end

    def content_candidate(document)
      root = document.at_css("body")
      return unless root
      return if multiple_content_units?(root)

      DomTextScorer.call(root)
    end

    # Several independent articles/items make "the" content ambiguous, so the fallback
    # fails closed. Teasers, comments and nested articles are not independent units:
    # only units of comparable size to the largest one count.
    def multiple_content_units?(root)
      UNIT_SELECTORS.any? { |selector| ambiguous_units?(root, selector) }
    end

    def ambiguous_units?(root, selector)
      units = root.css(selector).select { |unit| unit.ancestors(selector).empty? }
      sizes = units.each_with_object([]) do |unit, acc|
        length = unit.xpath(".//text()").sum { |t| @metrics.normalized_length(t.text) }
        acc << length unless length.zero?
      end
      largest = sizes.max.to_i
      sizes.many? { |size| size >= largest * MIN_UNIT_RATIO }
    end

    # Nokogiri's Node#text concatenates text nodes with no separator, which glues
    # "<h1>Senior Developer</h1><p>Remote</p>" into "Senior DeveloperRemote".
    def readable_text(node)
      buffer = +""
      collect_text(node, buffer)
      buffer
    end

    def collect_text(node, buffer)
      if node.text?
        buffer << node.text
      elsif node.element?
        block = BLOCK_TAGS.include?(node.name)
        buffer << " " if block
        node.children.each { |child| collect_text(child, buffer) }
        buffer << " " if block
      end
    end

    def normalize_text(value)
      KeywordMatcher.normalize(value)
    end

    # Computes and caches per-subtree text and structural counts in a single pass.
    class NodeMetrics
      def initialize
        @measures = {}
        @page = Measure.new(text: 0, links: 0, paragraphs: 0, h1s: 0)
      end

      # One bottom-up pass; every later "how much of the page is this node?" is O(1).
      def measure_page(document)
        body = document.at_css("body")
        @page = body ? measure(body) : Measure.new(text: 0, links: 0, paragraphs: 0, h1s: 0)
      end

      def normalized_length(value)
        value.to_s.gsub(/[\s\u00a0]+/, " ").strip.length
      end

      # True for a wrapper that *is* the page (WebForms <form>, a content container that
      # happens to be named `cookie-policy`): it dominates the text AND carries the page's
      # headline or paragraphs. A big related-posts widget dominates a short page too, but
      # it never contains the page headline.
      def page_content_wrapper?(node)
        record = @measures[node.pointer_id]
        return false unless record && @page.text.positive?
        return false if record.text < @page.text * DOMINANT_RATIO

        sufficient_content_share?(record)
      end

      private

      def measure(node)
        totals = {
          text: 0,
          links: 0,
          paragraphs: node.name == "p" ? 1 : 0,
          h1s: node.name == "h1" ? 1 : 0
        }
        measure_children(node, totals)
        @measures[node.pointer_id] = build_measure(node, totals)
      end

      def measure_children(node, totals)
        node.children.each { |child| accumulate_child(child, totals) }
      end

      def accumulate_child(child, totals)
        if child.text?
          totals[:text] += normalized_length(child.text)
        elsif child.element?
          child_measure = measure(child)
          totals[:text] += child_measure.text
          totals[:links] += child_measure.links
          totals[:paragraphs] += child_measure.paragraphs
          totals[:h1s] += child_measure.h1s
        end
      end

      def build_measure(node, totals)
        Measure.new(
          text: totals[:text],
          links: node.name == "a" ? totals[:text] : totals[:links],
          paragraphs: totals[:paragraphs],
          h1s: totals[:h1s]
        )
      end

      def sufficient_content_share?(record)
        if @page.h1s.positive?
          record.h1s.positive?
        elsif @page.paragraphs.positive?
          record.paragraphs >= (@page.paragraphs * DOMINANT_RATIO).ceil
        else
          record.links < record.text * LINK_HEAVY_RATIO
        end
      end
    end
  end
end
