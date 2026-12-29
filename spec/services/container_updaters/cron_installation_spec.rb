# frozen_string_literal: true

require "rails_helper"
require "open3"
require "tmpdir"

RSpec.describe "Native container-updater cron installation" do
  let(:project_root) { Rails.root.to_s }
  let(:fake_bin) { Dir.mktmpdir("fake-crontab") }
  let(:crontab_file) { File.join(fake_bin, "installed-crontab") }
  let(:crontab_command) { File.join(fake_bin, "crontab") }

  before do
    File.write(crontab_command, <<~SH)
      #!/bin/sh
      if [ "$1" = "-l" ]; then
        [ -f "$FAKE_CRONTAB_FILE" ] || exit 1
        cat "$FAKE_CRONTAB_FILE"
      else
        cp "$1" "$FAKE_CRONTAB_FILE"
      fi
    SH
    FileUtils.chmod(0o755, crontab_command)
    File.write(File.join(fake_bin, "docker"), "#!/bin/sh\nexit 0\n")
    FileUtils.chmod(0o755, File.join(fake_bin, "docker"))
  end

  after { FileUtils.remove_entry(fake_bin) }

  it "installs the former Sidekiq times as UTC native cron entries and preserves unrelated entries" do
    File.write(crontab_file, "# existing user entry\n15 4 * * * /usr/bin/backup\n")

    run_installer
    installed = File.read(crontab_file)

    expect(installed).to include("# existing user entry", "15 4 * * * /usr/bin/backup")
    expect(installed).to include("CRON_TZ=UTC")
    cron_path = Regexp.escape(installer_env.fetch("PATH"))
    escaped_root = Regexp.escape(project_root)
    expect(installed).to match(%r{0 13 \* \* \* PATH=#{cron_path} #{escaped_root}/script/container_updaters/searxng})
    expect(installed).to match(%r{10 13 \* \* \* PATH=#{cron_path} #{escaped_root}/script/container_updaters/fourget})
    expect(installed).to match(%r{15 13 \* \* \* PATH=#{cron_path} #{escaped_root}/script/container_updaters/yacy})
    expect(installed).to match(%r{20 13 \* \* \* PATH=#{cron_path} #{escaped_root}/script/container_updaters/degoog})
  end

  it "replaces its managed block instead of adding duplicate entries" do
    2.times { run_installer }

    installed = File.read(crontab_file)
    expect(installed.scan("# BEGIN brute-force-finder container updaters").length).to eq(1)
    expect(installed.scan("script/container_updaters/searxng").length).to eq(1)
  end

  it "launches a one-off app container through Docker Compose without starting dependencies" do
    docker_log = File.join(fake_bin, "docker.log")
    File.write(File.join(fake_bin, "docker"), "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$FAKE_DOCKER_LOG\"\n")
    FileUtils.chmod(0o755, File.join(fake_bin, "docker"))

    stdout, stderr, status = Open3.capture3(
      installer_env.merge("FAKE_DOCKER_LOG" => docker_log),
      "bash", Rails.root.join("script/container_updaters/degoog").to_s, "--dry-run"
    )

    expect(status).to be_success, "#{stdout}\n#{stderr}"
    command = File.read(docker_log)
    expect(command).to include("compose", "run --rm --no-deps -T", "--entrypoint ruby")
    expect(command).to include("/app/script/container_updaters/update.rb degoog --dry-run")
  end

  it "keeps application maintenance jobs in Sidekiq Cron and removes container updaters from it" do
    schedule = YAML.load_file(Rails.root.join("config/schedule.yml"))

    expect(schedule.keys).to contain_exactly("nightly_scraping_job", "stale_verification_sweep_job")
    expect(schedule.values.map { |job| job.fetch("class") }).to contain_exactly(
      "System::NightlyScrapingCronJob", "System::StaleVerificationSweepJob"
    )
  end

  it "removes only its own managed entries" do
    run_installer
    run_remover

    installed = File.read(crontab_file)
    expect(installed).not_to include("brute-force-finder container updaters")
    expect(installed).not_to include("script/container_updaters/")
  end

  def run_installer
    stdout, stderr, status = Open3.capture3(installer_env, "bash", Rails.root.join("bin/install-container-updater-cron").to_s)
    expect(status).to be_success, "#{stdout}\n#{stderr}"
  end

  def run_remover
    stdout, stderr, status = Open3.capture3(installer_env, "bash", Rails.root.join("bin/remove-container-updater-cron").to_s)
    expect(status).to be_success, "#{stdout}\n#{stderr}"
  end

  def installer_env
    {
      "CRONTAB_BIN" => crontab_command,
      "FAKE_CRONTAB_FILE" => crontab_file,
      "PATH" => [fake_bin, ENV.fetch("PATH", "")].join(File::PATH_SEPARATOR)
    }
  end
end
