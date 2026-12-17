# frozen_string_literal: true

module Results
  class UrlHighlighter
    include ActionView::Helpers::OutputSafetyHelper
    include ActionView::Helpers::TagHelper

    def self.call(...) = new(...).call

    def initialize(result, view_context)
      @result = result
      @view_context = view_context
    end

    def call
      url = @result.url
      return url if url.blank?

      uri = parse_uri(url)
      return escape_text(url) unless uri&.host

      process_valid_url(url, uri)
    rescue Addressable::URI::InvalidURIError, URI::InvalidURIError
      escape_text(url)
    end

    private

    def parse_uri(url)
      Addressable::URI.parse(url)
    rescue Addressable::URI::InvalidURIError, URI::InvalidURIError
      nil
    end

    def escape_text(text)
      ERB::Util.html_escape(text)
    end

    def process_valid_url(url, uri)
      host = uri.host
      path = uri.path.presence || "/"
      query = uri.query.present? ? "?#{uri.query}" : ""
      highlight_data = target_highlight_data(path)

      return format_url_parts_without_target(url, host, path, query) if highlight_data[:domain].blank?

      format_url_with_target(url, host, path, query, highlight_data)
    end

    def format_url_with_target(url, host, path, query, highlight_data)
      domain = Results::UrlMatcher.clean_domain(highlight_data[:domain])
      domain_matches = host_matches_target?(host, domain)
      pattern = domain_matches ? highlight_data[:pattern] : nil

      format_url_parts(
        full_url: url,
        host: host,
        path: path,
        query: query,
        target_domain: domain,
        pattern_str: pattern,
        pattern_matched: domain_matches && highlight_data[:pattern_matched]
      )
    end

    def target_highlight_data(path)
      snapshot = persisted_target_highlight_data
      return snapshot if snapshot

      target = find_target_for_result(path)
      return {} if target.blank? || target.domain.blank?

      pattern = find_active_matched_pattern(target, path)
      { domain: target.domain, pattern: pattern&.path_pattern, pattern_matched: pattern.present? }
    end

    def persisted_target_highlight_data
      domain = result_attribute(:target_domain)
      return if domain.blank?

      pattern = result_attribute(:target_pattern)
      { domain: domain, pattern: pattern, pattern_matched: pattern.present? }
    end

    def result_attribute(name)
      return unless @result.respond_to?(:has_attribute?) && @result.has_attribute?(name)

      @result.public_send(name)
    rescue ActiveModel::MissingAttributeError
      nil
    end

    def find_target_for_result(path)
      search = @result.search
      return nil unless search&.user_id

      matching_targets = cached_user_targets(search).select do |target|
        Results::UrlMatcher.domain_matches?(@result.url, target)
      end
      matching_targets.find { |target| find_active_matched_pattern(target, path).present? } || matching_targets.first
    end

    def cached_user_targets(search)
      if search.instance_variable_defined?(:@cached_user_targets)
        return search.instance_variable_get(:@cached_user_targets)
      end

      targets = Target.joins(:category)
                      .where(categories: { user_id: search.user_id })
                      .includes(:target_patterns)
                      .distinct
                      .to_a
      search.instance_variable_set(:@cached_user_targets, targets)
    end

    def find_active_matched_pattern(target, path)
      active_patterns = target.target_patterns.select(&:is_active)

      active_patterns.sort_by { |pattern| -pattern.path_pattern.length }.find do |pattern|
        Results::UrlMatcher.match_pattern?(path, pattern.path_pattern)
      end
    end

    def format_url_parts_without_target(full_url, host, path, query)
      scheme_and_prefix = full_url.split(host).first || "https://"
      safe_join([escape_text(scheme_and_prefix), escape_text(host), escape_text(path), escape_text(query)])
    end

    def format_url_parts(options)
      scheme_and_prefix = options[:full_url].split(options[:host]).first || "https://"
      highlighted_host = build_highlighted_host(options[:host], options[:target_domain])
      highlighted_path = build_highlighted_path(
        options[:path], options[:pattern_str], pattern_matched: options[:pattern_matched]
      )

      safe_join([escape_text(scheme_and_prefix), highlighted_host, highlighted_path, escape_text(options[:query])])
    end

    def build_highlighted_host(host, target_domain)
      if host.downcase == target_domain || host.downcase.end_with?(".#{target_domain}")
        subdomain_part = host[0...(host.length - target_domain.length)]
        highlighted_domain = content_tag(
          :span, escape_text(host.last(target_domain.length)), class: "text-breeze-text font-bold"
        )
        safe_join([escape_text(subdomain_part), highlighted_domain])
      else
        escape_text(host)
      end
    end

    def build_highlighted_path(path, pattern_str, pattern_matched: false)
      return escape_text(path) if pattern_str.blank? || pattern_str == "/"

      if pattern_str.include?("*")
        return escape_text(path) unless pattern_matched || Results::UrlMatcher.match_pattern?(path, pattern_str)

        return content_tag(:span, escape_text(path), class: "text-indigo-400 font-semibold")
      end

      highlight_static_pattern(path, pattern_str)
    end

    def highlight_static_pattern(path, pattern_str)
      start_index = path.downcase.index(pattern_str.downcase)
      return escape_text(path) unless start_index

      before = path[0...start_index]
      matched = path[start_index, pattern_str.length]
      after = path[(start_index + pattern_str.length)..]
      safe_join([
                  escape_text(before),
                  content_tag(:span, escape_text(matched), class: "text-indigo-400 font-semibold"),
                  escape_text(after)
                ])
    end

    def host_matches_target?(host, target_domain)
      normalized_host = host.downcase.delete_prefix("www.")
      normalized_host == target_domain || normalized_host.end_with?(".#{target_domain}")
    end
  end
end
