# frozen_string_literal: true

module QuickSearch
  class Store
    module Scripts
      UPDATE = <<~LUA
        local raw = redis.call('GET', KEYS[1])
        if not raw then return nil end
        local data = cjson.decode(raw)
        if data['status'] == 'cleared' then return nil end
        local attributes = cjson.decode(ARGV[1])
        for key, value in pairs(attributes) do
          data[key] = value
        end
        local encoded = cjson.encode(data)
        redis.call('SET', KEYS[1], encoded, 'EX', ARGV[2])
        return encoded
      LUA

      COMPLETE_VERIFICATION = <<~LUA
        local raw = redis.call('GET', KEYS[1])
        if not raw then return nil end

        local data = cjson.decode(raw)
        if data['status'] == 'cleared' then return nil end

        local claimed = redis.call('SET', KEYS[2], '1', 'NX', 'EX', ARGV[1])
        if not claimed then return nil end

        local completed = tonumber(data['verification_completed_count'] or 0) + 1
        local pending = math.max(tonumber(data['verification_pending_count'] or 0) - 1, 0)
        local total = tonumber(data['verification_total_count'] or 0)

        data['verification_completed_count'] = completed
        data['verification_pending_count'] = pending

        if pending == 0 and data['engines_finished'] then
          data['status'] = 'completed'
          data['active_engine'] = cjson.null
          data['message'] = 'Search complete — ' .. tostring(tonumber(data['results_count'] or 0)) ..
                           ' results found.'
        else
          data['status'] = 'verifying'
          data['active_engine'] = 'Verification'
          data['message'] = 'Verifying results (' .. tostring(completed) .. '/' .. tostring(total) .. ')…'
        end

        local encoded = cjson.encode(data)
        redis.call('SET', KEYS[1], encoded, 'EX', ARGV[1])
        return encoded
      LUA

      APPEND_RESULTS = <<~LUA
        local raw = redis.call('GET', KEYS[1])
        if not raw then return 0 end

        local data = cjson.decode(raw)
        if data['status'] == 'cleared' then return 0 end

        for index = 2, #ARGV do
          redis.call('RPUSH', KEYS[2], ARGV[index])
        end
        redis.call('EXPIRE', KEYS[2], ARGV[1])
        return #ARGV - 1
      LUA
    end
  end
end
