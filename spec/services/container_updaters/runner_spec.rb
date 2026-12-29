# frozen_string_literal: true

require "rails_helper"
require "tmpdir"
require "stringio"
require "container_updaters/runner"

RSpec.describe ContainerUpdaters::Runner do
  let(:docker_directory) { Dir.mktmpdir("fake-docker") }
  let(:docker_log) { File.join(docker_directory, "docker.log") }
  let(:environment) do
    {
      "PATH" => [docker_directory, ENV.fetch("PATH", "")].join(File::PATH_SEPARATOR),
      "FAKE_DOCKER_LOG" => docker_log,
      "HOST_PROJECT_PATH" => "/host/brute-force-finder-app",
      "COMPOSE_PROJECT_NAME" => "brute-force-finder-app",
      "CONTAINER_UPDATER_MAX_ATTEMPTS" => "1",
      "CONTAINER_UPDATER_HEALTH_CHECK_INTERVAL" => "0",
      "CONTAINER_UPDATER_YACY_SMOKE_INTERVAL" => "0"
    }
  end
  let(:log_output) { StringIO.new }
  let(:logger) { Logger.new(log_output) }
  let(:runner) { described_class.new(service, env: environment, logger: logger, sleeper: ->(_seconds) {}) }

  before { install_fake_docker }
  after { FileUtils.remove_entry(docker_directory) }

  describe "#run" do
    context "when dry-run is enabled" do
      let(:service) { "searxng" }

      it "prints all configured containers without invoking Docker" do
        environment["SEARXNG_URLS"] = "http://searxng_1:8080,http://searxng_2:8080,http://searxng_3:8080"

        runner.run(dry_run: true)

        expect(log_output.string).to include("Would recreate searxng_3")
        expect(File.exist?(docker_log)).to be(false)
      end
    end

    context "when updating Degoog" do
      let(:service) { "degoog" }

      before do
        stub_request(:get, "http://degoog:4444/search?q=test").to_return(status: 200, body: "{}")
      end

      it "pulls the configured image, recreates the service, waits for health and smoke-tests it" do
        runner.run

        commands = File.read(docker_log)
        expect(commands).to include("pull ghcr.io/degoog-org/degoog:latest")
        expect(commands).to include("compose -p brute-force-finder-app")
        expect(commands).to include("up -d --no-deps --force-recreate --remove-orphans degoog")
        expect(a_request(:get, "http://degoog:4444/search?q=test")).to have_been_made.once
      end

      it "uses an image override when configured" do
        environment["DEGOOG_IMAGE"] = "example.test/degoog:stable"

        runner.run

        expect(File.read(docker_log)).to include("pull example.test/degoog:stable")
      end

      it "does not run the smoke test when the recreated container never becomes healthy" do
        environment["CONTAINER_UPDATER_HEALTH_CHECK_MAX_ATTEMPTS"] = "1"
        environment["FAKE_DOCKER_HEALTH"] = "starting"
        stub_request(:get, "http://degoog:4444/search?q=test").to_return(status: 200, body: "{}")

        expect { runner.run }.to raise_error(/failed health check/)
        expect(a_request(:get, "http://degoog:4444/search?q=test")).not_to have_been_made
      end
    end

    context "when updating 4get" do
      let(:service) { "fourget" }

      it "requires the expected JSON health payload" do
        stub_request(:get, "http://fourget:80/api/v1/web?s=test")
          .to_return(status: 200, body: { status: "ok", web: [] }.to_json)

        expect { runner.run }.not_to raise_error
      end

      it "fails when the provider payload is not ready" do
        stub_request(:get, "http://fourget:80/api/v1/web?s=test")
          .to_return(status: 200, body: { status: "unavailable", web: [] }.to_json)

        expect { runner.run }.to raise_error(/status is not 'ok'/)
      end
    end

    context "when updating SearXNG" do
      let(:service) { "searxng" }

      it "updates every URL configured in SEARXNG_URLS" do
        environment["SEARXNG_URLS"] = "http://searxng_1:8080,http://searxng_2:8080"
        stub_request(:get, "http://searxng_1:8080/search?q=test&format=json")
          .to_return(status: 200, body: { results: [] }.to_json)
        stub_request(:get, "http://searxng_2:8080/search?q=test&format=json")
          .to_return(status: 200, body: { results: [] }.to_json)

        runner.run

        commands = File.read(docker_log)
        expect(commands.scan("pull searxng/searxng:latest").length).to eq(1)
        expect(commands).to include("up -d --no-deps --force-recreate --remove-orphans searxng_1")
        expect(commands).to include("up -d --no-deps --force-recreate --remove-orphans searxng_2")
      end
    end

    context "when updating YaCy" do
      let(:service) { "yacy" }

      before do
        stub_request(:get, "http://yacy:8090/yacysearch.json?query=test")
          .to_return(status: 200, body: { channels: [] }.to_json)
      end

      it "cleans the running container index before recreation" do
        runner.run

        commands = File.read(docker_log)
        expect(commands).to include("exec finder_yacy sh -c rm -rf /opt/yacy_search_server/DATA/INDEX/*")
        expect(commands).to include("up -d --no-deps --force-recreate --remove-orphans yacy")
      end

      it "cleans the named volume when the container is not running" do
        environment["FAKE_DOCKER_RUNNING"] = "false"

        runner.run

        expect(File.read(docker_log)).to include("run --rm -v brute-force-finder-app_yacy_data:/data")
      end
    end

    context "when a Docker command fails" do
      let(:service) { "degoog" }

      before do
        stub_request(:get, "http://degoog:4444/search?q=test")
          .with(
            headers: {
              "Accept" => "application/json",
              "Accept-Encoding" => "gzip;q=1.0,deflate;q=0.6,identity;q=0.3",
              "Host" => "degoog:4444"
            }
          )
          .to_return(status: 200, body: "", headers: {})
      end

      it "does not continue when pulling the image fails" do
        environment["FAKE_DOCKER_FAIL_PULL"] = "1"

        expect { runner.run }.to raise_error(/Command failed.*docker pull/)
        expect(File.read(docker_log)).not_to include("compose")
      end

      it "retries a transient Docker pull failure using the native runner retry policy" do
        environment["CONTAINER_UPDATER_MAX_ATTEMPTS"] = "2"
        environment["FAKE_DOCKER_FAIL_PULL_ONCE"] = "1"
        environment["FAKE_DOCKER_MARKER"] = File.join(docker_directory, "pull-failed-once")

        runner.run

        commands = File.read(docker_log)
        expect(commands.scan(/^pull /).length).to eq(2)
      end
    end
  end

  def install_fake_docker
    script = <<~SH
      #!/bin/sh
      printf '%s\\n' "$*" >> "$FAKE_DOCKER_LOG"

      case "$1" in
        pull)
          [ "${FAKE_DOCKER_FAIL_PULL:-0}" = "1" ] && exit 1
          if [ "${FAKE_DOCKER_FAIL_PULL_ONCE:-0}" = "1" ] && [ ! -f "$FAKE_DOCKER_MARKER" ]; then
            touch "$FAKE_DOCKER_MARKER"
            exit 1
          fi
          ;;
        compose)
          ;;
        inspect)
          case "$3" in
            *State.Running*) printf '%s\\n' "${FAKE_DOCKER_RUNNING:-true}" ;;
            *State.Health*) printf '%s\\n' "${FAKE_DOCKER_HEALTH:-healthy}" ;;
            *State.Status*) printf '%s\\n' "${FAKE_DOCKER_STATUS:-running}" ;;
            *Mounts*) printf '%s\\n' "/host/brute-force-finder-app" ;;
          esac
          ;;
        logs)
          printf '%s\\n' "fixture container logs"
          ;;
      esac

      exit 0
    SH
    path = File.join(docker_directory, "docker")
    File.write(path, script)
    FileUtils.chmod(0o755, path)
  end
end
