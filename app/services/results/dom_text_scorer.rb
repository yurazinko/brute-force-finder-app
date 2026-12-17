# frozen_string_literal: true

module Results
  # Accumulates text metrics from DOM leaves to their ancestors and discovers
  # the dominant content subtree without relying on semantic or CSS selectors.
  class DomTextScorer
    Metrics = Struct.new(
      :text_length,
      :link_text_length,
      :paragraph_count,
      :h1_count,
      keyword_init: true
    )
    Candidate = Struct.new(:node, :depth, :metrics, keyword_init: true)

    PARAGRAPH_TAGS = %w[p].freeze
    H1_TAGS = %w[h1].freeze
    # A nested block must retain most of the document root's usable text.
    MAIN_CONTENT_RATIO = 0.6
    PARAGRAPH_LINK_PENALTY = 0.85
    DIRECTORY_LINK_PENALTY = 0.25

    def self.call(root)
      new(root).call
    end

    def initialize(root)
      @root = root
      @candidates = []
    end

    def call
      root_metrics = summarize(@root, 0)
      @link_penalty = root_metrics.paragraph_count.positive? ? PARAGRAPH_LINK_PENALTY : DIRECTORY_LINK_PENALTY
      return unless effective_text_length(root_metrics).positive?

      best_descendant(root_metrics)&.node || @root
    end

    private

    def summarize(node, depth)
      child_metrics = node.element_children.map { |child| summarize(child, depth + 1) }
      metrics = build_metrics(node, child_metrics)
      add_candidate(node, depth, metrics)
      metrics
    end

    def build_metrics(node, child_metrics)
      text_length = direct_text_length(node) + child_metrics.sum(&:text_length)
      link_text_length = node.name == "a" ? text_length : child_metrics.sum(&:link_text_length)
      paragraph_count = count_tag(node, PARAGRAPH_TAGS) + child_metrics.sum(&:paragraph_count)
      h1_count = count_tag(node, H1_TAGS) + child_metrics.sum(&:h1_count)

      Metrics.new(
        text_length: text_length,
        link_text_length: link_text_length,
        paragraph_count: paragraph_count,
        h1_count: h1_count
      )
    end

    def direct_text_length(node)
      node.children.sum { |child| child.text? ? normalized_length(child.text) : 0 }
    end

    def normalized_length(value)
      value.to_s.gsub(/[\s\u00a0]+/, " ").strip.length
    end

    def count_tag(node, tags)
      tags.include?(node.name) ? 1 : 0
    end

    def effective_text_length(metrics)
      metrics.text_length - (metrics.link_text_length * @link_penalty)
    end

    def add_candidate(node, depth, metrics)
      return unless metrics.text_length.positive?

      @candidates << Candidate.new(node: node, depth: depth, metrics: metrics)
    end

    def best_descendant(root_metrics)
      minimum_text = effective_text_length(root_metrics) * MAIN_CONTENT_RATIO
      minimum_paragraphs = (root_metrics.paragraph_count * MAIN_CONTENT_RATIO).ceil

      @candidates.reduce(nil) do |best, candidate|
        next best if candidate.node.equal?(@root)
        next best if effective_text_length(candidate.metrics) < minimum_text
        next best unless preserves_page_structure?(candidate.metrics, root_metrics, minimum_paragraphs)

        better_candidate?(candidate, best) ? candidate : best
      end
    end

    # The candidate must keep the page heading. Pages often carry several <h1>
    # (a logo, per-section headings), so requiring *all* of them would force the
    # candidate up to a wrapper that also contains the site header.
    def preserves_page_structure?(candidate_metrics, root_metrics, minimum_paragraphs)
      candidate_metrics.h1_count >= [root_metrics.h1_count, 1].min &&
        candidate_metrics.paragraph_count >= minimum_paragraphs
    end

    def better_candidate?(candidate, current)
      return true unless current

      return true if candidate.depth > current.depth
      return false if candidate.depth < current.depth

      effective_text_length(candidate.metrics) > effective_text_length(current.metrics)
    end
  end
end
