# frozen_string_literal: true

module Results
  class UrlMatcher
    def self.matches?(url, target)
      new(url, target).matches?
    end

    def self.domain_matches?(url, target)
      new(url, target).domain_matches?
    end

    def self.matched_pattern(url, target)
      new(url, target).matched_pattern
    end

    def self.match_pattern?(path, pattern_str)
      return false if path.blank? || pattern_str.blank?

      normalized_path = normalize_path(path)
      normalized_pattern = normalize_path(pattern_str)
      regex = wildcard_regex(normalized_pattern)

      normalized_path.match?(regex)
    rescue RegexpError
      false
    end

    def self.normalize_path(path)
      value = path.to_s.downcase
      value = "/#{value}" unless value.start_with?("/")
      value == "/" ? value : value.sub(%r{/+\z}, "")
    end

    def self.wildcard_regex(pattern)
      body = pattern.delete_prefix("/")
      body = expand_terminal_suffix_wildcard(body)
      body = expand_deep_wildcards(body)
      Regexp.new("\\A/#{escape_wildcards(body)}\\z", Regexp::IGNORECASE)
    end

    def self.expand_terminal_suffix_wildcard(body)
      return body unless terminal_suffix_wildcard?(body)

      body.sub(/\*\z/, "__SUFFIX_ANY__")
    end
    private_class_method :expand_terminal_suffix_wildcard

    def self.terminal_suffix_wildcard?(body)
      body.length > 1 && body.end_with?("*") && !body.end_with?("/*") && !body.end_with?("**")
    end
    private_class_method :terminal_suffix_wildcard?

    def self.expand_deep_wildcards(body)
      return "__DEEP_ANY__" if body == "**"
      return "#{body.delete_suffix('/**')}__DEEP_SUFFIX__" if body.end_with?("/**")

      body.gsub("/**/", "__DEEP_MIDDLE__")
          .gsub("**/", "__DEEP_PREFIX__")
          .gsub("**", "__DEEP_ANY__")
    end
    private_class_method :expand_deep_wildcards

    def self.escape_wildcards(body)
      Regexp.escape(body)
            .gsub("__SUFFIX_ANY__", ".*")
            .gsub("__DEEP_PREFIX__", "(?:[^/]+/)*")
            .gsub("__DEEP_MIDDLE__", "(?:/[^/]+)*/")
            .gsub("__DEEP_SUFFIX__", "(?:/[^/]+)*")
            .gsub("__DEEP_ANY__", "(?:[^/]+(?:/[^/]+)*)?")
            .gsub("\\*", "[^/]*")
    end
    private_class_method :escape_wildcards

    def initialize(url, target)
      @url = url
      @target = target
      @www_prefix = Utils::UrlNormalizer::WWW_PREFIX
    end

    def domain_matches?
      return false if @target.blank? || @target.domain.blank?

      target_domain = self.class.clean_domain(@target.domain, @www_prefix)

      uri = Addressable::URI.parse(@url.to_s)
      return false if uri.nil? || uri.host.blank?

      self.class.host_matches_domain?(uri.host, target_domain, @www_prefix)
    rescue Addressable::URI::InvalidURIError, URI::InvalidURIError
      false
    end

    def matches?
      return false unless domain_matches?

      return true if active_sorted_patterns.empty?

      uri = Addressable::URI.parse(@url)
      path_matches?(uri.path)
    rescue Addressable::URI::InvalidURIError, URI::InvalidURIError
      false
    end

    def matched_pattern
      return nil unless domain_matches?

      uri = Addressable::URI.parse(@url)
      find_matching_pattern(uri.path)
    rescue Addressable::URI::InvalidURIError, URI::InvalidURIError
      nil
    end

    def active_patterns?
      active_sorted_patterns.any?
    end

    def self.clean_domain(domain, www_prefix = Utils::UrlNormalizer::WWW_PREFIX)
      domain.to_s.sub(%r{\Ahttps?://}, "").downcase.delete_prefix(www_prefix).delete_suffix("/")
    end

    def self.host_matches_domain?(host, target_domain, www_prefix = Utils::UrlNormalizer::WWW_PREFIX)
      normalized_host = host.to_s.downcase.delete_prefix(www_prefix)
      normalized_domain = clean_domain(target_domain, www_prefix)
      return false if normalized_host.blank? || normalized_domain.blank?

      normalized_host == normalized_domain || normalized_host.end_with?(".#{normalized_domain}")
    end

    def self.active_sorted_patterns(patterns)
      patterns.select(&:is_active).sort_by { |pattern| -pattern.path_pattern.length }
    end

    def self.matched_pattern_for_path(path, patterns)
      active_sorted_patterns(patterns).find { |pattern| match_pattern?(path, pattern.path_pattern) }
    end

    private

    def path_matches?(result_path)
      return true if active_sorted_patterns.empty?

      clean_result_path = self.class.normalize_path(result_path)
      active_sorted_patterns.any? { |pattern| self.class.match_pattern?(clean_result_path, pattern.path_pattern) }
    end

    def find_matching_pattern(result_path)
      return nil if active_sorted_patterns.empty?

      clean_result_path = self.class.normalize_path(result_path)
      active_sorted_patterns.find { |pattern| self.class.match_pattern?(clean_result_path, pattern.path_pattern) }
    end

    def active_sorted_patterns
      return [] if @target.blank?

      @active_sorted_patterns ||= self.class.active_sorted_patterns(@target.target_patterns)
    end
  end
end
