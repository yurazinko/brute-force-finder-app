# frozen_string_literal: true

module Results
  class DomainThrottle
    DEFAULT_TTL = 3.seconds

    # Atomically hands out evenly spaced fetch slots per domain, using Redis server time.
    # Returns how many milliseconds from now the caller's slot starts (0 = go now).
    # The key outlives the last reserved slot, so spacing survives long backlogs.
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

    # Reserves the domain's next free slot. Returns the delay in seconds (Float) until it
    # starts; 0.0 means the caller may fetch immediately. Unlike acquire? the caller never
    # has to poll: it schedules itself once, at its slot.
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
