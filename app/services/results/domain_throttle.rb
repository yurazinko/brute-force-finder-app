# frozen_string_literal: true

module Results
  class DomainThrottle
    DEFAULT_TTL = 3.seconds

    # Reserve evenly spaced per-domain slots using Redis server time.
    RESERVE_SCRIPT = <<~LUA
      local t = redis.call('TIME')
      local now = t[1] * 1000 + math.floor(t[2] / 1000)
      local interval = tonumber(ARGV[1])
      local slot = now
      local next_free = tonumber(redis.call('GET', KEYS[1]))
      if next_free and next_free > now then slot = next_free end
      redis.call('SET', KEYS[1], slot + interval, 'PX', (slot - now) + interval + 60000)
      return slot - now
    LUA

    def self.acquire?(domain, expires_in: DEFAULT_TTL)
      normalized_domain = domain.to_s.downcase.strip
      raise ArgumentError, "Domain is required" if normalized_domain.blank?

      ttl = expires_in.to_i
      raise ArgumentError, "Throttle TTL must be positive" unless ttl.positive?

      result = Sidekiq.redis do |redis|
        redis.set("domain_throttle:#{normalized_domain}", "1", nx: true, ex: ttl)
      end

      result == "OK"
    end

    # Returns the delay until the next reserved slot; callers do not need to poll.
    def self.reserve(domain, interval: DEFAULT_TTL)
      normalized_domain = domain.to_s.downcase.strip
      raise ArgumentError, "Domain is required" if normalized_domain.blank?

      interval_ms = (interval.to_f * 1000).to_i
      raise ArgumentError, "Throttle interval must be positive" unless interval_ms.positive?

      delay_ms = Sidekiq.redis do |redis|
        redis.call("EVAL", RESERVE_SCRIPT, 1, "domain_slot:#{normalized_domain}", interval_ms)
      end

      delay_ms.to_i / 1000.0
    end
  end
end
