# frozen_string_literal: true

module Results
  # Extracts the page's actual content before relevance keywords are evaluated.
  # Nokodown uses Readability-style paragraph scoring and removes common page
  # chrome/recommendation widgets. The semantic fallback deliberately refuses
  # to scan the whole body: it only considers explicit content containers.
  class MainContentExtractor
    Extraction = Struct.new(:text, :quality, :mode, :source, keyword_init: true) do
      def primary? = quality == :primary
      def degraded? = quality == :degraded
      def failed? = quality == :failed
    end

    def self.call(html, url: nil)
      new(html, url: url).call
    end

    def initialize(html, url: nil)
      @html = html.to_s
      @url = url
    end

    def call
      # Nokodown's :article and :page modes are first-class extraction modes.
      # :page covers listings, product pages, documentation, forums and other
      # non-article layouts. Only :full/:none or parser failures use our
      # conservative, domain-agnostic structural fallback.
      extract_with_nokodown || semantic_fallback || failed_extraction
    rescue StandardError => e
      # Fail closed. In particular, do not retry semantic_fallback here: an
      # exception from the fallback must not escape and turn an extraction
      # failure into a generic page-fetch error.
      Rails.logger.warn("[MainContentExtractor] Extraction failed for #{@url}: #{e.class}: #{e.message}")
      failed_extraction
    end

    private

    def extract_with_nokodown
      extracted = nokodown_result
      return unless extracted && supported_nokodown_mode?(extracted.mode)

      build_nokodown_extraction(extracted)
    rescue LoadError, StandardError => e
      log_nokodown_failure(e)
      nil
    end

    def nokodown_result
      require "nokodown"
      Nokodown.extract(@html, url: @url, main_content: true, images: false, links: false, title: false)
    end

    def supported_nokodown_mode?(mode)
      %i[article page].include?(mode.to_s.downcase.to_sym)
    end

    def build_nokodown_extraction(extracted)
      text = normalize_text(extracted.markdown)
      return if text.blank?

      Extraction.new(text: text, quality: :primary, mode: extracted.mode.to_s.downcase.to_sym, source: :nokodown)
    end

    def log_nokodown_failure(error)
      Rails.logger.warn("[MainContentExtractor] Nokodown unavailable for #{@url}: #{error.class}: #{error.message}")
    end

    def semantic_fallback
      extracted_text = Results::SemanticPageFallback.call(@html, url: @url)
      return if extracted_text.blank?

      text = normalize_text(extracted_text)
      return if text.blank?

      Extraction.new(text: text, quality: :degraded, mode: :semantic_fallback, source: :semantic_fallback)
    end

    # Strip Markdown delimiters only in syntactic positions. Characters that
    # are meaningful inside identifiers (`C#`, `id_rsa`, `api_key`, hashtags)
    # must survive extraction so the same keyword matcher can find them.
    def normalize_text(value)
      text = value.to_s
                  .gsub(/!\[[^\]]*\]\([^)]*\)/, " ")
                  .gsub(/\[([^\]]+)\]\([^)]*\)/, '\1')
                  .gsub(/^\s{0,3}\#{1,6}\s+/, " ")
                  .gsub(/^\s{0,3}>\s?/, " ")
                  .gsub(/^\s{0,3}(?:[-+*]|\d+[.)])\s+/, " ")
                  .delete("`")
                  .gsub(/[\s\u00a0]+/, " ")
                  .strip

      KeywordMatcher.normalize(text)
    end

    def failed_extraction
      Extraction.new(text: "", quality: :failed, mode: :none, source: :none)
    end
  end
end
