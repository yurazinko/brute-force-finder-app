# frozen_string_literal: true

require "rails_helper"
require "tmpdir"

FAKE_DOCKER_SCRIPT = <<~SH
  #!/bin/sh
  printf '%s\n' "$*" >> "$FAKE_DOCKER_LOG"

  if [ "$1" = "pull" ] && [ "${FAKE_DOCKER_FAIL_PULL:-0}" = "1" ]; then
    exit 1
  fi

  if [ "$1" = "compose" ] && [ "${FAKE_DOCKER_FAIL_COMPOSE:-0}" = "1" ]; then
    exit 1
  fi

  case "$1" in
    inspect)
      case "$3" in
        *State.Running*) printf '%s\n' "${FAKE_DOCKER_RUNNING:-true}" ;;
        *State.Health*) printf '%s\n' "${FAKE_DOCKER_HEALTH:-healthy}" ;;
        *State.Status*) printf '%s\n' "${FAKE_DOCKER_STATUS:-running}" ;;
        *Mounts*) printf '%s\n' "${FAKE_DOCKER_MOUNT_SOURCE:-}" ;;
      esac
      ;;
    logs)
      printf '%s\n' "fixture container logs"
      ;;
  esac

  exit 0
SH

RSpec.describe "System container updater jobs", type: :job do
  let(:docker_log) { File.join(@docker_directory, "docker.log") }

  around do |example|
    Dir.mktmpdir("fake-docker") do |directory|
      @docker_directory = directory
      install_fake_docker(directory)
      with_fake_docker_environment(directory, docker_log) { example.run }
    end
  end

  before do
    stub_const("System::BaseContainerUpdaterJob::HEALTH_CHECK_INTERVAL", 0)
    stub_const("System::YacyUpdaterJob::SMOKE_TEST_INTERVAL", 0)
  end

  it "pulls, recreates, waits for health and smoke-tests every configured engine" do
    stub_const("System::YacyUpdaterJob::SMOKE_TEST_MAX_ATTEMPTS", 1)
    stub_search_engine_health_endpoints

    [
      System::DegoogUpdaterJob,
      System::FourgetUpdaterJob,
      System::SearxngUpdaterJob,
      System::YacyUpdaterJob
    ].each do |job_class|
      expect { job_class.new.perform }.not_to raise_error
    end

    commands = File.read(docker_log)
    expect(commands).to include("pull ghcr.io/degoog-org/degoog:latest")
    expect(commands).to include("pull luuul/4get:latest")
    expect(commands).to include("pull searxng/searxng:latest")
    expect(commands).to include("pull yacy/yacy_search_server:latest-alpine")
    expect(commands).to include("compose")
    expect(commands).to include("exec finder_yacy")
  end

  it "uses the named Docker volume when the YaCy container is not running" do
    ENV["FAKE_DOCKER_RUNNING"] = "false"
    stub_const("System::YacyUpdaterJob::SMOKE_TEST_MAX_ATTEMPTS", 1)
    stub_get_endpoint("http://yacy:8090/yacysearch.json").to_return(
      status: 200,
      body: { channels: [] }.to_json
    )

    System::YacyUpdaterJob.new.perform

    expect(File.read(docker_log)).to include("run --rm -v brute-force-finder-app_yacy_data:/data")
    expect(File.read(docker_log)).not_to include("exec finder_yacy")
  end

  it "stops before Compose when pulling the image fails" do
    ENV["FAKE_DOCKER_FAIL_PULL"] = "1"

    expect { System::DegoogUpdaterJob.new.perform }
      .to raise_error(RuntimeError, /Failed to pull image/)

    expect(File.read(docker_log)).not_to include("compose")
  end

  it "returns empty output and logs when a command cannot be started" do
    output = System::BaseContainerUpdaterJob.new.send(:capture_cmd, "missing-docker-command")

    expect(output).to eq("")
  end

  it "fails the update when the recreated container never becomes healthy" do
    ENV["FAKE_DOCKER_HEALTH"] = "starting"
    stub_const("System::BaseContainerUpdaterJob::HEALTH_CHECK_MAX_ATTEMPTS", 1)

    expect { System::SearxngUpdaterJob.new.perform }
      .to raise_error(RuntimeError, /failed check \(status: 'running'\)/)
  end

  it "fails immediately when the recreated container exits and includes its logs" do
    ENV["FAKE_DOCKER_STATUS"] = "exited"

    expect { System::FourgetUpdaterJob.new.perform }
      .to raise_error(RuntimeError, /exited unexpectedly\. Logs:\nfixture container logs/)
  end

  it "does not continue when Docker Compose cannot recreate a service" do
    ENV["FAKE_DOCKER_FAIL_COMPOSE"] = "1"

    expect { System::DegoogUpdaterJob.new.perform }
      .to raise_error(RuntimeError, /Failed to execute docker compose recreate for degoog/)

    expect(File.read(docker_log)).to include("pull ghcr.io/degoog-org/degoog:latest")
  end

  it "fails YaCy smoke testing when the response has no channels payload" do
    stub_const("System::YacyUpdaterJob::SMOKE_TEST_MAX_ATTEMPTS", 1)
    stub_get_endpoint("http://yacy:8090/yacysearch.json")
      .with(query: { query: "test" })
      .to_return(status: 200, body: { status: "ok" }.to_json)

    expect { System::YacyUpdaterJob.new.perform }
      .to raise_error(RuntimeError, /Smoke test failed for yacy/)
  end

  it "fails provider smoke tests for unsuccessful HTTP responses" do
    stub_get_endpoint("http://degoog:4444/search").to_return(status: 503)
    stub_get_endpoint("http://fourget/api/v1/web").to_return(
      status: 200,
      body: { status: "unavailable", web: [] }.to_json
    )
    stub_get_endpoint("http://searxng_1:8080/search").to_return(status: 503)

    expect { System::DegoogUpdaterJob.new.perform }
      .to raise_error(RuntimeError, /Smoke test failed for degoog.*HTTP code 503/)
    expect { System::FourgetUpdaterJob.new.perform }
      .to raise_error(RuntimeError, /Smoke test failed for fourget.*status is not 'ok'/)
    expect { System::SearxngUpdaterJob.new.perform }
      .to raise_error(RuntimeError, /Smoke test failed for searxng_1.*status code 503/)
  end

  private

  def install_fake_docker(directory)
    path = File.join(directory, "docker")
    File.write(path, FAKE_DOCKER_SCRIPT)
    FileUtils.chmod(0o755, path)
  end

  def with_fake_docker_environment(directory, log_path)
    original_path = ENV.fetch("PATH", "")
    fake_keys = %w[
      FAKE_DOCKER_LOG FAKE_DOCKER_RUNNING FAKE_DOCKER_STATUS FAKE_DOCKER_HEALTH
      FAKE_DOCKER_MOUNT_SOURCE FAKE_DOCKER_FAIL_PULL FAKE_DOCKER_FAIL_COMPOSE
    ]
    original_values = fake_keys.index_with { |key| ENV.fetch(key, nil) }
    fake_keys.each { |key| ENV.delete(key) }
    ENV["PATH"] = [directory, original_path].compact_blank.join(File::PATH_SEPARATOR)
    ENV["FAKE_DOCKER_LOG"] = log_path

    yield
  ensure
    ENV["PATH"] = original_path
    original_values.each do |key, value|
      value.nil? ? ENV.delete(key) : ENV[key] = value
    end
  end

  def stub_get_endpoint(url)
    endpoint = URI.parse(url)
    port_pattern = endpoint.port == endpoint.default_port ? "(?::#{endpoint.default_port})?" : ":#{endpoint.port}"
    address = "#{endpoint.scheme}://#{endpoint.host}"
    matcher = /\A#{Regexp.escape(address)}#{port_pattern}#{Regexp.escape(endpoint.path)}(?:\?.*)?\z/
    stub_request(:get, matcher)
  end

  def stub_search_engine_health_endpoints
    stub_basic_health_endpoints
    stub_searxng_health_endpoints
    stub_yacy_health_endpoint
  end

  def stub_basic_health_endpoints
    stub_get_endpoint("http://degoog:4444/search").to_return(status: 200)
    stub_get_endpoint("http://fourget/api/v1/web").to_return(
      status: 200,
      body: { status: "ok", web: [] }.to_json
    )
  end

  def stub_searxng_health_endpoints
    System::SearxngUpdaterJob::CONTAINER_COUNT.times do |index|
      stub_get_endpoint("http://searxng_#{index + 1}:8080/search").to_return(
        status: 200,
        body: { results: [] }.to_json
      )
    end
  end

  def stub_yacy_health_endpoint
    stub_get_endpoint("http://yacy:8090/yacysearch.json").to_return(
      status: 200,
      body: { channels: [] }.to_json
    )
  end
end
