# frozen_string_literal: true

require "time"

module Results
  module PageFetching
    class CookieJar
      Cookie = Struct.new(:name, :value, :host, :path, :secure, :expires_at, keyword_init: true)

      def initialize
        @cookies = {}
      end

      def absorb(response, request_uri)
        response_cookie_headers(response).each { |header| store(header, request_uri) }
      end

      def header_for(uri)
        remove_expired_cookies
        matching = []
        @cookies.each_value { |cookie| matching << cookie if cookie_matches?(cookie, uri) }
        matching.sort_by! { |cookie| -cookie.path.length }
        matching.each_with_object([]) { |cookie, parts| parts << "#{cookie.name}=#{cookie.value}" }.join("; ").presence
      end

      private

      def response_cookie_headers(response)
        return [] unless response

        raw_response = response.respond_to?(:response) ? response.response : response
        return Array(raw_response.get_fields("set-cookie")) if raw_response.respond_to?(:get_fields)

        headers = response.respond_to?(:headers) ? response.headers : response
        value = headers["set-cookie"] || headers["Set-Cookie"] if headers.respond_to?(:[])
        Array(value)
      end

      def store(header, request_uri)
        key, cookie, max_age = parse_cookie(header, request_uri)
        return unless key
        return @cookies.delete(key) if max_age && max_age <= 0

        @cookies[key] = cookie
      end

      def parse_cookie(header, request_uri)
        parts = header.to_s.split(";")
        name, value = parts.shift.to_s.split("=", 2)
        return if name.blank? || value.nil?

        attributes = parse_attributes(parts)
        return unless valid_domain?(attributes["domain"], request_uri.host)

        path = cookie_path(attributes, request_uri)
        key = [request_uri.host.downcase, path, name]
        max_age = Integer(attributes["max-age"], exception: false)
        [key, build_cookie(name, value, path, attributes, request_uri), max_age]
      end

      def cookie_path(attributes, request_uri)
        path = attributes["path"]
        path.to_s.start_with?("/") ? path : default_path(request_uri.path)
      end

      def build_cookie(name, value, path, attributes, request_uri)
        Cookie.new(
          name: name,
          value: value,
          host: request_uri.host.downcase,
          path: path,
          secure: attributes.key?("secure"),
          expires_at: expiry_time(attributes)
        )
      end

      def parse_attributes(parts)
        parts.each_with_object({}) do |part, attributes|
          name, value = part.strip.split("=", 2)
          attributes[name.to_s.downcase] = value.to_s.delete_prefix("\"").delete_suffix("\"")
        end
      end

      def valid_domain?(domain, request_host)
        return true if domain.blank?

        normalized = domain.delete_prefix(".").downcase
        host = request_host.to_s.downcase
        host == normalized || host.end_with?(".#{normalized}")
      end

      def expiry_time(attributes)
        max_age = Integer(attributes["max-age"], exception: false)
        return Time.zone.now + max_age if max_age
        return Time.httpdate(attributes["expires"]) if attributes["expires"].present?

        nil
      rescue ArgumentError
        nil
      end

      def default_path(request_path)
        path = request_path.to_s
        return "/" unless path.start_with?("/") && path.count("/") > 1

        path.rpartition("/").first.presence || "/"
      end

      def cookie_matches?(cookie, uri)
        cookie.host == uri.host.to_s.downcase && path_matches?(cookie.path, uri.path) &&
          (!cookie.secure || uri.scheme == "https")
      end

      def path_matches?(cookie_path, request_path)
        path = request_path.to_s.presence || "/"
        return true if path == cookie_path
        return false unless path.start_with?(cookie_path)

        cookie_path.end_with?("/") || path[cookie_path.length] == "/"
      end

      def remove_expired_cookies
        now = Time.zone.now
        @cookies.delete_if { |_key, cookie| cookie.expires_at && cookie.expires_at <= now }
      end
    end
  end
end
