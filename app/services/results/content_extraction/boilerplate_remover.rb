# frozen_string_literal: true

module Results
  module ContentExtraction
    class BoilerplateRemover
      RELATED_HEADING = /
        \A(?:
          related\ content|related\ items|
          recommended(?:\ items|\ resources|\ products)?|similar\ (?:content|items|resources)
        )\z
      /ix

      SELECTORS = [
        "script", "style", "noscript", "template", "svg", "nav", "footer", "aside",
        "iframe", "object", "embed", "button", "[role='navigation']",
        "[role='complementary']", "[hidden]", "[inert]",
        "body > header", "body > [role='banner']"
      ].freeze
      GUARDED_SELECTORS = ["form", "[aria-hidden='true']"].freeze
      HIDDEN_STYLE = /(?:\A|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\b/i
      IDENTIFIER_PATTERN = Regexp.union(
        /\b(?:similar|related|recommend(?:ed|ation|ations)?|suggest(?:ed|ion|ions)?|popular|trending)\b/i,
        /\b(?:side[\s_-]*bar|navigation|breadcrumb|pagination|comments?|share|advert(?:isement)?)\b/i,
        /\b(?:promo(?:tion)?|newsletter|cookie|consent|social|menus?|widgets?|carousels?)\b/i,
        /\b(?:sponsored|subscribe|modals?|popups?|overlays?|toolbars?)\b/i,
        /\b(?:table[\s_-]*of[\s_-]*contents|you[\s_-]*may[\s_-]*like)\b/i,
        /\b(?:more|other)[\s_-]+(?:from|stories|articles|items|products|posts|content)\b/i
      )

      def self.call(document)
        new(document).call
      end

      def initialize(document)
        @document = document
        @metrics = DomMetrics.new
      end

      def call
        @document.css(SELECTORS.join(", ")).remove
        remove_hidden_by_style
        @metrics.measure_page(@document)
        remove_guarded
        remove_identified_boilerplate
        remove_related_sections
        @document
      end

      private

      def remove_hidden_by_style
        @document.css("[style]").each do |node|
          node.remove if node["style"].to_s.match?(HIDDEN_STYLE) && !page_root?(node)
        end
      end

      def remove_guarded
        @document.css(GUARDED_SELECTORS.join(", ")).each do |node|
          node.remove unless @metrics.page_content_wrapper?(node)
        end
      end

      def remove_identified_boilerplate
        @document.css("[id], [class], [data-testid], [aria-label]").each do |node|
          next if page_root?(node)

          node.remove if boilerplate_identifier?(node) && !@metrics.page_content_wrapper?(node)
        end
      end

      def remove_related_sections
        @document.css("h1, h2, h3, h4, h5, h6").each do |heading|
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
          break if section_heading?(sibling, level)

          sibling.remove
          sibling = following
        end
      end

      def section_heading?(node, level)
        node.element? && node.name.match?(/\Ah[1-6]\z/) && node.name[1].to_i <= level
      end

      def boilerplate_identifier?(node)
        identifier = [node["id"], node["class"], node["data-testid"], node["aria-label"]]
                     .compact.join(" ")
                     .gsub(/([a-z0-9])([A-Z])/, '\\1 \\2')
                     .tr("_", " ")
        identifier.match?(IDENTIFIER_PATTERN)
      end

      def page_root?(node)
        %w[html body].include?(node.name)
      end
    end
  end
end
