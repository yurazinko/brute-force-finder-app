# frozen_string_literal: true

require "addressable/uri"
require "digest"

module Utils
  class UrlNormalizer
    WWW_PREFIX = "www."

    def self.normalize(url, target_configs: {})
      return nil if url.blank?

      canonicalize_uri(parse_uri(url), target_configs)
    rescue Addressable::URI::InvalidURIError, TypeError
      nil
    end

    def self.canonicalize_uri(uri, target_configs)
      return nil unless valid_http_uri?(uri)

      canonicalize_scheme!(uri)
      uri.normalize!
      uri.host = extract_domain(uri.host)
      uri.fragment = nil
      uri.query = nil unless should_keep_query?(uri.host, target_configs)
      uri.path = canonical_path(uri.path)
      uri.to_s
    end
    private_class_method :canonicalize_uri

    def self.valid_http_uri?(uri)
      uri&.host.present? && uri.scheme.present?
    end
    private_class_method :valid_http_uri?

    def self.canonicalize_scheme!(uri)
      original_scheme = uri.scheme.downcase
      remove_default_port!(uri, original_scheme)
      uri.scheme = "https" if %w[http https].include?(original_scheme)
    end
    private_class_method :canonicalize_scheme!

    def self.remove_default_port!(uri, scheme)
      default_port = { "http" => 80, "https" => 443 }[scheme]
      uri.port = nil if default_port && uri.port == default_port
    end
    private_class_method :remove_default_port!

    # Keep the engine-returned request URL (including its query string) for
    # verification. `normalize` is for identity/deduplication, not fetching.
    def self.fetch_url(url)
      return nil if url.blank?

      uri = parse_uri(url)
      return nil if uri&.host.blank? || uri&.scheme.blank?

      uri.fragment = nil
      uri.normalize.to_s
    rescue Addressable::URI::InvalidURIError, TypeError
      nil
    end

    def self.extract_domain(host)
      return nil if host.blank?

      downcased_host = host.to_s.downcase
      downcased_host.start_with?(WWW_PREFIX) ? downcased_host.delete_prefix(WWW_PREFIX) : downcased_host
    end

    def self.clean_domain_string(domain_str)
      uri = Addressable::URI.parse(domain_str.to_s.sub(%r{\A(?!https?://)}i, "https://"))
      extract_domain(uri.host)
    rescue Addressable::URI::InvalidURIError
      host = domain_str.to_s.sub(%r{\Ahttps?://}i, "").split("/").first
      extract_domain(host)
    end

    def self.hash(url, target_configs: {})
      normalized_url = normalize(url, target_configs: target_configs)
      return nil if normalized_url.blank?

      Digest::SHA256.hexdigest(normalized_url)
    end

    def self.parse_uri(url)
      Addressable::URI.parse(url.to_s.strip)
    end

    def self.canonical_path(path)
      normalized = path.to_s
      return "" if normalized == "/"

      normalized.sub(%r{/+\z}, "")
    end

    def self.should_keep_query?(domain, target_configs)
      target_configs.any? do |target_domain, allow_query|
        downcased_target = target_domain.to_s.downcase
        (domain == downcased_target || domain.end_with?(".#{downcased_target}")) && allow_query
      end
    end
  end
end
