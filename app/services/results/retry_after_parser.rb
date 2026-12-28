# frozen_string_literal: true

require "time"

module Results
  class RetryAfterParser
    MAX_SECONDS = 24 * 60 * 60

    def self.seconds(value, now: Time.zone.now)
      header = value.to_s.strip
      return if header.blank?

      seconds = Integer(header, exception: false)
      seconds ||= (Time.httpdate(header) - now).ceil
      seconds.clamp(1, MAX_SECONDS)
    rescue ArgumentError, TypeError
      nil
    end
  end
end
