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

      matches_normalized?(normalized_text, normalized_keyword)
    end

    # Prefer multi-word alternatives over component words. A page may contain
    # both "ruby" and "ruby on rails"; returning the first alternative would
    # hide the phrase whenever the shorter term appears earlier in the query.
    def self.first_match(text, keywords)
      normalized_text = normalize(text)
      return if normalized_text.empty?

      candidates = []
      Array(keywords).each_with_index do |keyword, index|
        normalized_keyword = normalize(keyword)
        next if normalized_keyword.empty?

        candidates << [keyword, normalized_keyword, normalized_keyword.count(" "), index]
      end
      candidates.sort_by! { |_keyword, _normalized, spaces, index| [-spaces, index] }

      candidates.each do |keyword, normalized_keyword, _spaces, _index|
        return keyword if matches_normalized?(normalized_text, normalized_keyword)
      end

      nil
    end

    def self.any_match?(text, keywords)
      Array(keywords).any? { |keyword| include?(text, keyword) }
    end

    def self.matches_normalized?(text, keyword)
      expression = /(?<![\p{Alnum}_])#{Regexp.escape(keyword)}(?![\p{Alnum}_])/u
      text.match?(expression)
    end
    private_class_method :matches_normalized?
  end
end
