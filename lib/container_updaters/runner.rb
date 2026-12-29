# frozen_string_literal: true

require "logger"
require_relative "docker_client"
require_relative "smoke_tester"

module ContainerUpdaters
  class Runner
    PROJECT_NAME = "brute-force-finder-app"
    MAX_ATTEMPTS = 4
    RETRY_DELAYS = [60, 120, 240].freeze

    SERVICES = {
      "degoog" => {
        image_env: "DEGOOG_IMAGE",
        default_image: "ghcr.io/degoog-org/degoog:latest",
        containers: [{ service: "degoog", container_name: "finder_degoog" }]
      },
      "fourget" => {
        image_env: "FOURGET_IMAGE",
        default_image: "luuul/4get:latest",
        containers: [{ service: "fourget", container_name: "finder_4get" }]
      },
      "searxng" => {
        image_env: "SEARXNG_IMAGE",
        default_image: "searxng/searxng:latest"
      },
      "yacy" => {
        image_env: "YACY_IMAGE",
        default_image: "yacy/yacy_search_server:latest-alpine",
        containers: [{ service: "yacy", container_name: "finder_yacy" }]
      }
    }.freeze

    def initialize(service, env: ENV, logger: Logger.new($stdout), sleeper: Kernel.method(:sleep))
      @service_name = service.to_s
      @service_config = SERVICES.fetch(@service_name) do
        raise ArgumentError, "Unknown container updater '#{@service_name}'. Supported: #{SERVICES.keys.join(', ')}"
      end
      @env = env
      @logger = logger
      @sleeper = sleeper
      @docker = DockerClient.new(env: env, logger: logger, sleeper: sleeper)
      @smoke_tester = SmokeTester.new(@service_name, env: env, logger: logger, sleeper: sleeper)
    end

    def run(dry_run: false)
      return print_plan if dry_run

      attempts = 0
      begin
        attempts += 1
        perform_update
        log(:info, "Update completed successfully")
      rescue StandardError => e
        raise if attempts >= max_attempts

        delay = RETRY_DELAYS.fetch(attempts - 1, RETRY_DELAYS.last)
        log(:warn, "Attempt #{attempts}/#{max_attempts} failed: #{e.message}. Retrying in #{delay}s")
        @sleeper.call(delay)
        retry
      end
    rescue StandardError => e
      log(:error, "Update failed after #{attempts} attempt(s): #{e.message}")
      raise
    end

    private

    def perform_update
      log(:info, "Pulling latest image #{image_name}")
      @docker.pull_latest_image(image_name)
      container_configs.each { |info| process_container(info) }
    end

    def process_container(info)
      @docker.clean_yacy_cache(info[:container_name], project_name: project_name) if @service_name == "yacy"
      log(:info, "Recreating #{info[:service]} using Docker Compose")
      @docker.recreate_container(info[:service], project_name: project_name)
      @docker.wait_for_healthy_status(info[:container_name])
      @smoke_tester.run(info)
      log(:info, "#{info[:service]} is healthy and passed its smoke test")
    end

    def container_configs
      return @service_config[:containers] if @service_config[:containers]

      searxng_urls.each_with_index.map do |_url, index|
        service_index = index + 1
        { service: "searxng_#{service_index}", container_name: "finder_searxng_#{service_index}" }
      end
    end

    def searxng_urls
      urls = @env.fetch("SEARXNG_URLS", "http://searxng_1:8080").split(",").filter_map do |url|
        stripped = url.strip
        stripped unless stripped.empty?
      end
      raise "SEARXNG_URLS does not contain any configured instances" if urls.empty?

      urls
    end

    def image_name
      @env.fetch(@service_config[:image_env], @service_config[:default_image])
    end

    def project_name
      @env.fetch("COMPOSE_PROJECT_NAME", PROJECT_NAME)
    end

    def max_attempts
      @env.fetch("CONTAINER_UPDATER_MAX_ATTEMPTS", MAX_ATTEMPTS.to_s).to_i
    end

    def print_plan
      log(:info, "Dry run: no Docker commands will be executed")
      log(:info, "Image: #{image_name}")
      container_configs.each do |info|
        log(:info, "Would recreate #{info[:service]} (#{info[:container_name]}) and run its smoke test")
      end
      true
    end

    def log(level, message)
      @logger.public_send(level, "[ContainerUpdater][#{@service_name}] #{message}")
    end
  end
end
