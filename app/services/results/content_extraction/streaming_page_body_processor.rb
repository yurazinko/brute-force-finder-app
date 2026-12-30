# frozen_string_literal: true

module Results
  module ContentExtraction
    class StreamingPageBodyProcessor
      HTML_DOCUMENT_PATTERN = /
        \A(?:\uFEFF)?\s*(?:<!--.*?-->\s*)*(?:
          <!doctype\s+html|
          <\?xml\b.*?\?>\s*(?:<!--.*?-->\s*)*<html\b|
          <(?:html|head|body|main|article|section|div|p|h[1-6]|ul|ol|li|table|header|footer|nav)\b
        )
      /imx

      def self.call(body, url:, response:, truncated:)
        new(body, url: url, response: response, truncated: truncated).call
      end

      def initialize(body, url:, response:, truncated:)
        @body = body.to_s
        @url = url
        @response = response
        @truncated = truncated
      end

      def call
        case resolved_content_type
        when "text/html", "application/xhtml+xml"
          html_result("text/html")
        when "text/plain", "text/markdown"
          plain_or_html_result(resolved_content_type)
        when "application/pdf"
          unsupported_result(resolved_content_type)
        else
          unsupported_result(resolved_content_type.presence || "application/octet-stream")
        end
      end

      private

      def resolved_content_type
        type = declared_type
        return sniff_content_type if type.blank? || type == "application/octet-stream"

        type
      end

      def declared_type
        response_header("content-type").to_s.split(";", 2).first.to_s.strip.downcase
      end

      def sniff_content_type
        return "application/pdf" if @body.start_with?("%PDF-")
        return "text/html" if html_document?

        return "application/octet-stream" unless valid_utf8_body?

        "text/plain"
      end

      def plain_or_html_result(type)
        return html_result("text/html") if html_document?

        plain_text_result(type)
      end

      def html_result(type)
        extraction = ContentExtraction::MainContentExtractor.call(html_body, url: @url)
        PageFetcher::FetchResult.new(
          text: extraction.text,
          status: extraction_status(extraction),
          extraction_source: extraction.source,
          truncated: @truncated,
          status_code: @response&.code&.to_i,
          content_type: type
        )
      end

      def plain_text_result(type)
        text = Results::KeywordMatcher.normalize(@body)
        PageFetcher::FetchResult.new(
          text: text,
          status: plain_text_status(text),
          extraction_source: :plain_text,
          truncated: @truncated,
          status_code: @response&.code&.to_i,
          content_type: type
        )
      end

      def plain_text_status(text)
        return :extraction_failed if text.blank?

        @truncated ? :degraded : :verified
      end

      def unsupported_result(type)
        PageFetcher::FetchResult.new(
          text: "",
          status: :unsupported_content_type,
          status_code: @response&.code&.to_i,
          content_type: type
        )
      end

      def extraction_status(extraction)
        return :extraction_failed if extraction.failed?
        return :degraded if @truncated || extraction.degraded?

        :verified
      end

      def html_document?
        html_body.match?(HTML_DOCUMENT_PATTERN)
      end

      def html_body
        utf8_body
      end

      def valid_utf8_body?
        utf8_body.exclude?("\0")
      end

      def utf8_body
        body = @body.dup
        body.force_encoding(declared_charset || Encoding::UTF_8) if body.encoding == Encoding::BINARY
        body.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end

      def declared_charset
        charset = response_header("content-type").to_s[/\bcharset\s*=\s*["']?([^;\s"']+)/i, 1]
        Encoding.find(charset) if charset.present?
      rescue ArgumentError
        nil
      end

      def response_header(name)
        return unless @response

        ResponseHeader.read(@response, name)
      end
    end
  end
end
