# frozen_string_literal: true

require "addressable/uri"

module Results
  # Applies negative `-site:` dorks locally as a safety net in case an engine
  # returns a result that violates its own operator filtering.
  class ExcludedSiteMatcher
    def self.matches?(url, excluded_sites)
      return false if url.blank? || Array(excluded_sites).empty?

      result_host = normalized_host(Addressable::URI.parse(url).host)
      return false if result_host.blank?

      Array(excluded_sites).any? { |site| site_matches?(result_host, site) }
    rescue Addressable::URI::InvalidURIError
      false
    end

    def self.site_matches?(result_host, site)
      site_host = normalized_site_host(site)
      site_host.present? && host_matches?(result_host, site_host)
    end
    private_class_method :site_matches?

    def self.normalized_site_host(site)
      Addressable::URI.parse(site_uri(site)).host.then { |host| normalized_host(host) }
    end
    private_class_method :normalized_site_host

    def self.host_matches?(result_host, site_host)
      result_host == site_host || result_host.end_with?(".#{site_host}")
    end
    private_class_method :host_matches?

    def self.site_uri(site)
      value = site.to_s.strip
      value.match?(%r{\A[a-z][a-z0-9+.-]*://}i) ? value : "https://#{value}"
    end
    private_class_method :site_uri

    def self.normalized_host(host)
      value = host.to_s.downcase.delete_prefix("www.")
      value.presence
    end
    private_class_method :normalized_host
  end
end
