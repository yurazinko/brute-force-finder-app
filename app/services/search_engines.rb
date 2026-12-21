# frozen_string_literal: true

require "connection_pool"
require "redis"

module SearchEngines
  REDIS_POOL = ConnectionPool::Wrapper.new(size: 10, timeout: 5) do
    Redis.new(url: ENV.fetch("REDIS_URL", "redis://redis:6379/1"))
  end
end
