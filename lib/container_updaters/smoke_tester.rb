# frozen_string_literal: true

require "json"
require "logger"
require "net/http"
require "uri"

module ContainerUpdaters
  class SmokeTester
    YACY_MAX_ATTEMPTS = 20
    YACY_INTERVAL = 30

    def initialize(service_name, env: ENV, logger: Logger.new($stdout), sleeper: Kernel.method(:sleep))
      @service_name = service_name.to_s
      @env = env
      @logger = logger
      @sleeper = sleeper
    end

    def run(info)
      service_host = info.fetch(:service)
      case @service_name
      when "degoog" then smoke_test_degoog(service_host)
      when "fourget" then smoke_test_fourget(service_host)
      when "searxng" then smoke_test_searxng(service_host)
      when "yacy" then smoke_test_yacy(service_host)
      end
    end

    private

    def smoke_test_degoog(service_host)
      response = request("http://#{service_host}:4444/search?q=test")
      ensure_success_response!(response, service_host)
    end

    def smoke_test_fourget(service_host)
      response = request("http://#{service_host}:80/api/v1/web?s=test")
      ensure_success_response!(response, service_host)
      payload = parse_json!(response, service_host)
      raise "Smoke test payload status is not 'ok' (#{payload['status'].inspect})" unless payload["status"] == "ok"
      raise "Smoke test payload is missing 'web'" unless payload.key?("web")
    end

    def smoke_test_searxng(service_host)
      response = request("http://#{service_host}:8080/search?q=test&format=json")
      ensure_success_response!(response, service_host)
      payload = parse_json!(response, service_host)
      raise "Smoke test payload is missing 'results'" unless payload.key?("results")
    end

    def smoke_test_yacy(service_host)
      last_error = nil
      ready = false

      yacy_max_attempts.times do |attempt|
        ready, last_error = check_yacy_attempt(service_host)
        break if ready

        next if attempt == yacy_max_attempts - 1

        log(:info, "Waiting for YaCy HTTP endpoint on #{service_host} (#{attempt + 1}/#{yacy_max_attempts})")
        @sleeper.call(yacy_interval)
      end

      return if ready

      raise "Smoke test failed for #{service_host}: #{last_error}"
    end

    def check_yacy_attempt(service_host)
      response = request("http://#{service_host}:8090/yacysearch.json?query=test")
      ensure_success_response!(response, service_host)
      payload = parse_json!(response, service_host)
      return [true, nil] if payload.key?("channels")

      [false, "response payload is missing 'channels'"]
    rescue StandardError => e
      [false, e.message]
    end

    def request(url)
      uri = URI(url)
      request = Net::HTTP::Get.new(uri)
      request["Accept"] = "application/json"

      Net::HTTP.start(uri.hostname, uri.port, open_timeout: 5, read_timeout: 10) do |http|
        http.request(request)
      end
    end

    def ensure_success_response!(response, service_host)
      return if response.is_a?(Net::HTTPSuccess)

      raise "Smoke test failed for #{service_host}: HTTP #{response.code}"
    end

    def parse_json!(response, service_host)
      JSON.parse(response.body)
    rescue JSON::ParserError => e
      raise "Smoke test failed for #{service_host}: invalid JSON (#{e.message})"
    end

    def yacy_max_attempts
      @env.fetch("CONTAINER_UPDATER_YACY_SMOKE_MAX_ATTEMPTS", YACY_MAX_ATTEMPTS.to_s).to_i
    end

    def yacy_interval
      @env.fetch("CONTAINER_UPDATER_YACY_SMOKE_INTERVAL", YACY_INTERVAL.to_s).to_i
    end

    def log(level, message)
      @logger.public_send(level, "[ContainerUpdater][#{@service_name}] #{message}")
    end
  end
end
