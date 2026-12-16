# frozen_string_literal: true

module Results
  class StreamingPageBodyProcessor
    HTML_DOCUMENT_PATTERN = /
      \A\s*(?:
        <!doctype\s+html|
        <(?:html|head|body|main|article|section|div|p|h[1-6]|ul|ol|li|table|header|footer|nav)\b
      )
    /ix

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
      declared_type.presence || sniff_content_type
    end

    def declared_type
      response_header("content-type").to_s.split(";", 2).first.to_s.strip.downcase
    end

    def sniff_content_type
      return "application/pdf" if @body.start_with?("%PDF-")
      return "text/html" if html_document?

      utf8_body = @body.dup.force_encoding(Encoding::UTF_8)
      return "application/octet-stream" unless utf8_body.valid_encoding? && utf8_body.exclude?("\0")

      "text/plain"
    end

    def plain_or_html_result(type)
      return html_result("text/html") if html_document?

      plain_text_result(type)
    end

    def html_result(type)
      extraction = MainContentExtractor.call(@body, url: @url)
      PageFetcher::FetchResult.new(
        text: extraction.text,
        status: extraction_status(extraction),
        extraction_source: extraction.source,
        truncated: @truncated,
        status_code: @response&.code.to_i,
        content_type: type
      )
    end

    def plain_text_result(type)
      text = KeywordMatcher.normalize(@body)
      status = if text.present?
                 @truncated ? :degraded : :verified
               else
                 :extraction_failed
               end
      PageFetcher::FetchResult.new(
        text: text,
        status: status,
        extraction_source: :plain_text,
        truncated: @truncated,
        status_code: @response&.code.to_i,
        content_type: type
      )
    end

    def unsupported_result(type)
      PageFetcher::FetchResult.new(
        text: "",
        status: :unsupported_content_type,
        status_code: @response&.code.to_i,
        content_type: type
      )
    end

    def extraction_status(extraction)
      return :extraction_failed if extraction.failed?
      return :degraded if @truncated || extraction.degraded?

      :verified
    end

    def html_document?
      @body.match?(HTML_DOCUMENT_PATTERN)
    end

    def response_header(name)
      return unless @response

      headers = @response.respond_to?(:headers) ? @response.headers : @response
      headers[name] || headers[name.downcase] || headers[name.upcase]
    end
  end
end
