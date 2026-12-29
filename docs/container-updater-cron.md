# Native cron for search-container updates

The four external search-container updates are no longer Sidekiq jobs. The host OS cron triggers executable scripts in `script/container_updaters/`; each script starts a short-lived `app` Compose container to run the updater. The updater container has the same Compose network and Docker socket access as the development app service, so it can reach provider services by their Compose DNS names and manage containers through Docker.

Sidekiq Cron continues to own the application jobs in `config/schedule.yml` (nightly scraping and stale verification sweep). Container updates are deliberately not scheduled by Sidekiq anymore. After applying the change, restart Sidekiq once:

```bash
docker compose restart sidekiq
```

On startup, sidekiq-cron reloads the YAML schedule and removes previously persisted schedule-managed jobs that are no longer present in the file. This is the documented behavior of its bang-suffixed schedule loader. <https://www.rubydoc.info/gems/sidekiq-cron/Sidekiq%2FCron%2FJob.load_from_hash%21>

## Schedule

The previous Sidekiq Cron times are preserved in UTC, matching the default timezone of the existing app/Sidekiq containers:

| UTC | Script | Compose services |
| --- | --- | --- |
| 13:00 | `script/container_updaters/searxng` | `searxng_1..N` |
| 13:10 | `script/container_updaters/fourget` | `fourget` |
| 13:15 | `script/container_updaters/yacy` | `yacy` |
| 13:20 | `script/container_updaters/degoog` | `degoog` |

The schedule is maintained in `config/container_updaters.cron`. A single host-side `flock` lock serializes all four invocations. This preserves the old Sidekiq worker's single-concurrency behavior and prevents overlapping Docker Compose recreations. A failed update is retried up to four total attempts with 60/120/240-second delays.

## Requirements

Run these scripts on the Docker host, as the same user that normally runs `docker compose`:

- Docker Engine and the Docker Compose plugin;
- permission to access the Docker daemon;
- `cron`/`crontab` and `flock` (`util-linux`);
- the Compose project already checked out at a stable absolute path.

The `app` image must be buildable from `Dockerfile.dev`. The scripts use `docker compose run --no-deps`, so the existing application, database, Redis, and search services are not restarted just to launch the updater process. The search services themselves must already be running.

## Local testing

From the repository root:

1. Check Docker access and start the project services:

   ```bash
   docker compose ps
   docker compose up -d db redis tor_1 tor_2 tor_3 searxng_1 searxng_2 searxng_3 yacy fourget degoog
   ```

2. Build the `app` image if it has not been built yet:

   ```bash
   docker compose build app
   ```

3. Run a non-mutating dry run for each updater. This starts the temporary app container but does not pull images or recreate anything:

   ```bash
   script/container_updaters/searxng --dry-run
   script/container_updaters/fourget --dry-run
   script/container_updaters/yacy --dry-run
   script/container_updaters/degoog --dry-run
   ```

4. Test one real update manually. This pulls the current image, recreates the selected Compose service, waits for health, and runs its HTTP smoke test. It is not a dry run:

   ```bash
   script/container_updaters/degoog
   docker compose ps degoog
   docker compose logs --tail=80 degoog
   ```

5. Run the remaining services individually when ready:

   ```bash
   script/container_updaters/fourget
   script/container_updaters/searxng
   script/container_updaters/yacy
   ```

   YaCy clears its index cache before recreation, preserving the previous updater behavior. Do not run that test against data you need to keep.

6. Inspect logs:

   ```bash
   tail -n 100 log/container-updaters/degoog.log
   tail -n 100 log/container-updaters/fourget.log
   tail -n 100 log/container-updaters/searxng.log
   tail -n 100 log/container-updaters/yacy.log
   ```

   When scripts are run manually, redirect output if you want the same per-service log files as cron:

   ```bash
   script/container_updaters/degoog >> log/container-updaters/degoog.log 2>&1
   ```

## Automated tests

Run the new runner and cron-installer specs inside the app container:

```bash
docker compose run --rm app bin/test-system \
  spec/services/container_updaters/runner_spec.rb \
  spec/services/container_updaters/cron_installation_spec.rb
```

These tests use a fake Docker executable and a fake `crontab` command. They verify image pulls, Compose recreation arguments, health checks, each provider smoke-test contract, YaCy cache handling, dry-run behavior, cron timing, idempotent installation, preservation of unrelated crontab entries, and that the old updater entries are absent from Sidekiq Cron. They do not update real containers or alter the real user's crontab.

## Install / inspect / remove native cron entries

Install the managed entries for the current Unix user:

```bash
bin/install-container-updater-cron
crontab -l
```

The installer is idempotent and only replaces its own marked block; unrelated user crontab entries are preserved. It also records the installer shell's `PATH` on each managed cron command, so Docker installed outside cron's minimal default path remains discoverable without changing the environment of unrelated cron entries. Run it as the Docker-capable user, not via `sudo crontab`, unless root is intentionally the Docker operator.

Check that the host cron daemon is active:

```bash
systemctl status cron
```

To remove only these four updater entries:

```bash
bin/remove-container-updater-cron
```

The cron entries use `CRON_TZ=UTC`. If your host cron implementation does not support `CRON_TZ`, configure the host timezone to UTC or adjust the four entries to the intended timezone before installing.

## Useful operational settings

The host wrapper accepts these environment variables:

- `COMPOSE_PROJECT_NAME` — Compose project name; defaults to `brute-force-finder-app`.
- `CONTAINER_UPDATER_LOCK_TIMEOUT` — seconds to wait for another updater to finish; defaults to `7200`.

The Ruby runner accepts:

- `CONTAINER_UPDATER_MAX_ATTEMPTS` — whole-update attempts; defaults to `4`.
- `CONTAINER_UPDATER_HEALTH_CHECK_MAX_ATTEMPTS` / `CONTAINER_UPDATER_HEALTH_CHECK_INTERVAL` — defaults `30` / `15` seconds.
- `CONTAINER_UPDATER_YACY_SMOKE_MAX_ATTEMPTS` / `CONTAINER_UPDATER_YACY_SMOKE_INTERVAL` — defaults `20` / `30` seconds.

The scripts use the existing image variables `DEGOOG_IMAGE`, `FOURGET_IMAGE`, `SEARXNG_IMAGE`, `YACY_IMAGE`, and `SEARXNG_URLS`.
