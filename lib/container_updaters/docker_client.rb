# frozen_string_literal: true

require "logger"
require "open3"
require "socket"

module ContainerUpdaters
  class DockerClient
    HEALTH_CHECK_MAX_ATTEMPTS = 30
    HEALTH_CHECK_INTERVAL = 15

    def initialize(env: ENV, logger: Logger.new($stdout), sleeper: Kernel.method(:sleep))
      @env = env
      @logger = logger
      @sleeper = sleeper
    end

    def pull_latest_image(image_name)
      command!("docker", "pull", image_name)
    end

    def recreate_container(service_name, project_name:)
      command!(
        "docker", "compose",
        "-p", project_name,
        "-f", File.join(app_project_dir, "docker-compose.yml"),
        "--project-directory", host_project_path,
        "up", "-d", "--no-deps", "--force-recreate", "--remove-orphans", service_name,
        environment: { "PWD" => host_project_path }
      )
    end

    def wait_for_healthy_status(container_name)
      health_check_max_attempts.times do
        @sleeper.call(health_check_interval)
        state_status, health_status = inspect_container_status(container_name)

        return if state_status == "running" && %w[healthy running].include?(health_status)

        raise_container_exit(container_name) if state_status == "exited"
      end

      logs = command!("docker", "logs", "--tail", "40", container_name)
      last_status = command!("docker", "inspect", "--format", "{{.State.Status}}", container_name).strip
      raise "Container #{container_name} failed health check (status: '#{last_status}'). Logs:\n#{logs}"
    end

    def clean_yacy_cache(container_name, project_name:)
      log(:info, "Cleaning YaCy index cache")

      if container_running?(container_name)
        command!("docker", "exec", container_name, "sh", "-c", "rm -rf /opt/yacy_search_server/DATA/INDEX/*")
      else
        volume_name = "#{project_name}_yacy_data"
        command!("docker", "run", "--rm", "-v", "#{volume_name}:/data", "alpine:latest", "sh", "-c",
                 "rm -rf /data/INDEX/*")
      end
    rescue StandardError => e
      log(:warn, "Could not clean YaCy index cache: #{e.message}; continuing with container update")
    end

    private

    def inspect_container_status(container_name)
      state_status = command!("docker", "inspect", "--format", "{{.State.Status}}", container_name).strip
      health_status = command!(
        "docker", "inspect", "--format",
        "{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}",
        container_name
      ).strip

      [state_status, health_status]
    end

    def raise_container_exit(container_name)
      logs = command!("docker", "logs", "--tail", "40", container_name)
      raise "Container #{container_name} exited unexpectedly. Logs:\n#{logs}"
    end

    def container_running?(container_name)
      command!("docker", "inspect", "--format", "{{.State.Running}}", container_name).strip == "true"
    rescue StandardError
      false
    end

    def command!(*args, environment: {})
      command_environment = @env.respond_to?(:to_hash) ? @env.to_hash : @env.dup
      stdout, stderr, status = Open3.capture3(command_environment.merge(environment), *args)
      return stdout if status.success?

      details = [stderr, stdout].reject(&:empty?).join("\n")
      raise "Command failed (#{status.exitstatus}): #{args.join(' ')}#{"\n#{details}" unless details.empty?}"
    end

    def host_project_path
      @host_project_path ||= begin
        configured_path = @env["HOST_PROJECT_PATH"]
        if configured_path.to_s.empty?
          path = command!(
            "docker", "inspect", "--format",
            '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}',
            Socket.gethostname
          ).strip
          raise "Could not resolve the host project path from the /app Docker mount" if path.empty?

          path
        else
          configured_path
        end
      end
    end

    def app_project_dir
      @env.fetch("APP_PROJECT_DIR", "/app")
    end

    def health_check_max_attempts
      @env.fetch("CONTAINER_UPDATER_HEALTH_CHECK_MAX_ATTEMPTS", HEALTH_CHECK_MAX_ATTEMPTS.to_s).to_i
    end

    def health_check_interval
      @env.fetch("CONTAINER_UPDATER_HEALTH_CHECK_INTERVAL", HEALTH_CHECK_INTERVAL.to_s).to_i
    end

    def log(level, message)
      @logger.public_send(level, "[ContainerUpdater][docker] #{message}")
    end
  end
end
