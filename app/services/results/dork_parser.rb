# frozen_string_literal: true

module Results
  class DorkParser
    SEARCH_OPERATORS = %w[
      site tld from inurl allinurl intitle allintitle intext allintext
      filetype ext after before cache related define
    ].freeze

    Query = Struct.new(:groups, :excluded_terms, :excluded_sites, keyword_init: true) do
      def initialize(groups: [], excluded_terms: [], excluded_sites: [])
        normalized_groups = Array(groups).dup.map! do |group|
          terms = Array(group).dup.map!(&:to_s)
          terms.uniq!
          terms.freeze
        end
        normalized_terms = normalized_values(excluded_terms)
        normalized_sites = normalized_values(excluded_sites)

        super(
          groups: normalized_groups.freeze,
          excluded_terms: normalized_terms,
          excluded_sites: normalized_sites
        )
      end

      private

      def normalized_values(values)
        normalized = Array(values).dup.map!(&:to_s)
        normalized.uniq!
        normalized.freeze
      end
    end

    def self.parse(query_text)
      new(query_text).parse
    end

    def self.parse_groups(query_text)
      parse(query_text).groups
    end

    def initialize(query_text)
      @query_text = query_text.to_s
    end

    def parse
      return Query.new if @query_text.blank?

      parser = ExpressionParser.new(tokenize(sanitize_query(@query_text)))
      Query.new(
        groups: parser.parse,
        excluded_terms: parser.excluded_terms,
        excluded_sites: extract_excluded_sites(@query_text)
      )
    end

    private

    def extract_excluded_sites(text)
      sites = text.scan(/(?<![\p{Alnum}_-])-site:(?:"([^"]+)"|'([^']+)'|([^\s()]+))/i)
      sites.map! { |captures| captures.compact.first }
      sites.compact!
      sites
    end

    def sanitize_query(text)
      operator_pattern = Regexp.union(SEARCH_OPERATORS)
      text.gsub(/(?<![\p{Alnum}_-])-?(?:#{operator_pattern}):(?:"[^"]*"|'[^']*'|[^\s()]+)/i, " ")
    end

    def tokenize(text)
      text.scan(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[()]|[^\s()]+/).filter_map do |raw|
        if quoted_token?(raw)
          [raw[1...-1].gsub(/\\([\\"'])/, '\\1'), true]
        else
          token = raw.sub(/,+\z/, "")
          next if token.blank? || token.casecmp("/date").zero?

          [token, false]
        end
      end
    end

    def quoted_token?(token)
      token.start_with?('"', "'")
    end
  end
end
