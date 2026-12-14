# frozen_string_literal: true

module Results
  # The single matching implementation used by ranking and preview detection.
  # It preserves identifier punctuation (`C#`, `id_rsa`, `CI/CD`) while
  # enforcing word boundaries for ordinary words (`java` != `javascript`).
  class KeywordMatcher
    WORD_CHARACTER = /\A[\p{Alnum}_]\z/u

    def self.normalize(value)
      text = value.to_s.encode("UTF-8", invalid: :replace, undef: :replace)
      text.unicode_normalize(:nfc).downcase(:fold).gsub(/[\s\u00a0]+/, " ").strip
    rescue Encoding::CompatibilityError, ArgumentError
      value.to_s.downcase.strip
    end

    def self.include?(text, keyword)
      normalized_text = normalize(text)
      normalized_keyword = normalize(keyword)
      return false if normalized_text.empty? || normalized_keyword.empty?

      expression = /(?<![\p{Alnum}_])#{Regexp.escape(normalized_keyword)}(?![\p{Alnum}_])/u
      normalized_text.match?(expression)
    end

    def self.first_match(text, keywords)
      Array(keywords).find { |keyword| include?(text, keyword) }
    end

    def self.any_match?(text, keywords)
      Array(keywords).any? { |keyword| include?(text, keyword) }
    end
  end
end
