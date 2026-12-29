# Brute Force Finder
<img width="2016" height="1555" alt="Screenshot_20261101_200612" src="https://github.com/user-attachments/assets/add1c658-216a-474e-816a-696684dd1985" />

---

Brute Force Finder is a self-hosted application for running repeatable web searches across several search services and managing the pages they discover in one place.

It is built for a common research problem: the same query often has to be run against multiple search engines, target websites, or search operators. The results arrive in separate interfaces, overlap, contain irrelevant pages, and are difficult to track over time. Repeating that process manually makes it easy to miss useful pages and waste time reviewing the same URLs again.

Brute Force Finder turns that workflow into a searchable, reviewable pipeline: define a query, optionally scope it to target domains and URL paths, collect and consolidate results in background jobs, inspect relevance and verification status, and keep the useful findings in a persistent inbox.

## What problems it addresses

- **Fragmented discovery.** Search results from different engines are spread across different interfaces and formats. The application collects results through a common adapter layer and presents them in a single feed.
- **Repeated manual searches.** Saved campaigns retain query conditions and target-site selections, so recurring research does not have to be rebuilt each time.
- **Duplicate and low-signal results.** URLs are normalized and deduplicated within a campaign. Keyword-group matching and relevance scoring help distinguish likely matches from weaker candidates.
- **No reliable review history.** Results can be marked as unread, reviewed, starred, or trash. Filters and bulk actions make it easier to work through a large result set without maintaining a separate spreadsheet.
- **Unclear target performance.** The dashboard highlights productive domains and active targets that produce few relevant results, helping identify where search criteria or target configuration may need attention.

The application is primarily a search-and-review workflow, not a general-purpose web crawler or a job-board integration. Target websites scope search queries and can constrain matching URLs by path pattern. There is also a bounded YaCy fallback: when YaCy returns no results for a site-scoped query, the app can queue a crawl with a maximum depth of 3 and a limit of 200 pages. This is not an exhaustive crawl of the target website.

## How it works

1. **Build a query.** Use the visual query builder to compose keyword groups, or switch to raw mode for search-engine operators and custom syntax.
2. **Choose the scope.** Run a one-off Quick Search, or save the query as a campaign. Campaigns can be linked to categories of target websites; target domains are added to the generated queries using `site:`. Optional URL path patterns can narrow which pages from a target are accepted.
3. **Collect results.** The collection layer queries the configured search providers, converts their responses into a common result format, and removes duplicate URLs before they reach the result pipeline.
4. **Evaluate relevance.** Candidate results are checked against the query's keyword groups and assigned a relevance score. Background verification can fetch the result page and evaluate its content; CAPTCHA and fetch failures are kept as explicit verification states rather than treated as successful verification.
5. **Review and refine.** Work through the result inbox, filter by status, campaign, time range, keyword, or relevance, and use bulk actions to update visible or matching results.

## Features

### Quick Search

- Run a one-off query without first creating a saved campaign.
- See collection progress and incoming results as the search runs.
- View which search provider is currently being queried and which providers failed.
- Review relevance scores, matched keywords, and page-verification status.
- Transfer Quick Search results into a saved campaign when the search is worth keeping.

Quick Search state is temporary and stored in Redis with a one-hour TTL. Saving the search as a campaign is the path for retaining the query and importing its available results into the persistent database.

### Saved search campaigns

- Store a title, query conditions, optional time range, relevance mode, and linked target websites.
- Activate, pause, resume, complete, edit, clone, or delete campaigns.
- Generate target-specific prompts from the campaign query and each selected domain.
- Run collection and result processing in Sidekiq jobs instead of holding a browser request open.
- Stagger prompt jobs over a scheduling window and reactivate eligible campaigns through the recurring scraping schedule.
- Receive Turbo Stream updates for campaign progress, counters, and newly discovered results.

The relevance setting controls how keyword groups are evaluated:

- **Strict:** every keyword group must match.
- **Balanced:** the primary group and at least one supporting group must match (a single-group query only needs its primary group).

### Search query builder

The React-based Dork Query Configurator provides a visual wizard for grouped terms and an expert mode for raw query syntax. The query formatter recognizes operators including `site:`, `tld:`, `from:`, `inurl:`, `allinurl:`, `intitle:`, `allintitle:`, `intext:`, `allintext:`, `filetype:`, `ext:`, `after:`, `before:`, `cache:`, `related:`, and `define:`.

The visual wizard intentionally supports a subset of the full query syntax. Queries containing operators or structures it cannot represent remain available in Raw Expert Mode rather than being silently rewritten by the wizard.

### Target management

- Organize websites into user-owned categories.
- Configure a target's domain, active state, and whether query strings are allowed in matched URLs.
- Link targets to the campaigns that should search them.
- Add multiple active or inactive URL path patterns to a target.
- Edit path patterns by segments, including exact segments, folder wildcards, suffix wildcards, and truncating a path from a selected segment.
- Create a target and path pattern directly from a discovered result URL.

### Results inbox

Each persistent result stores its normalized URL, title, snippet/content, source engine, matched keywords, relevance score, verification state, and review status.

Available review states are:

- **Unread** — not yet triaged.
- **Interesting / Starred** — worth keeping for follow-up.
- **Watched / Reviewed** — already inspected.
- **Garbage / Trash** — not useful.

The inbox supports campaign selection, status filters, keyword search, time filters, relevance/date sorting, pagination, and bulk status changes. Bulk actions can target either the currently visible results or all results matching the selected filters. Less-relevant results can be shown separately from the main inbox.

### Relevance and page verification

- Parse query conditions into keyword groups.
- Match result URLs, titles, and search snippets against those groups.
- Calculate a relevance score from matched groups and the selected relevance mode.
- Fetch candidate pages asynchronously and re-evaluate their content.
- Distinguish verified pages, pending verification, CAPTCHA-blocked pages, and fetch errors.

A search provider or target website can still return incomplete data, throttle requests, block a fetch, or show a CAPTCHA. Those conditions are surfaced in the result and job state; the application does not guarantee that every result can be verified.

### Analytics and data portability

- View productive domains by relevant-result count and relevance score.
- Identify active targets with low result yield.
- Select a reporting period for dashboard metrics.
- Export selected user-owned application tables as NDJSON, including required parent-table dependencies.
- Import NDJSON backups and legacy JSON exports to restore or merge data.

## Search providers and privacy-aware infrastructure

The application has collector adapters for the following search services:

| Provider | Role |
| --- | --- |
| [SearXNG](https://docs.searxng.org/) | Meta-search backend; the Compose environment runs multiple local instances. |
| [4get](https://4get.ca/) | Search frontend/aggregator used as another result source. |
| [DeGoog](https://degoog.org/) | Search access through the self-hosted DeGoog service. |
| [YaCy](https://yacy.net/) | Self-hosted peer-based search backend. |

Campaign collection uses the configured collectors. Quick Search currently uses DeGoog, SearXNG, and 4get; YaCy is disabled for that flow.

The Docker Compose topology also includes Tor SOCKS5 proxies. The SearXNG, 4get, and DeGoog services have Tor-related proxy settings in the supplied development configuration. Routing is provider-specific: YaCy and application traffic are not universally routed through Tor. This setup can change the network path used by selected providers, but it does **not** make the application anonymous and does not guarantee protection from tracking, rate limits, blocks, or CAPTCHAs.

## Technology stack

| Area | Technologies |
| --- | --- |
| Language and framework | Ruby 4.0.10, Ruby on Rails 8.1.4.1 |
| Web server and assets | Puma 8.1, Propshaft |
| UI | Server-rendered ERB, Hotwire Turbo, Stimulus, TypeScript, React 19 for interactive builders |
| CSS and JavaScript build | Tailwind CSS 4.7, TypeScript 5.4, React 19, esbuild, Node.js 20, Yarn |
| Background jobs | Sidekiq 8.1, Sidekiq Cron |
| Persistence and cache | PostgreSQL 17 in the Docker Compose development environment; Redis 8 for jobs, cache, and temporary Quick Search state; Active Storage for export attachments |
| Authentication and request controls | Devise, Rack::Attack |
| Search infrastructure | SearXNG, 4get, DeGoog, YaCy, Tor SOCKS5 proxies |
| Testing | RSpec, Capybara, Cuprite/Ferrum, WebMock, DatabaseCleaner, SimpleCov |
| Static analysis and security | RuboCop, Brakeman, Bundler Audit |

PostgreSQL row-level security policies are used to isolate user-owned application records in the PostgreSQL schema. The checked-in production database configuration currently points to SQLite files, while the supplied Docker Compose development and CI environments use PostgreSQL. Review and align the production database configuration, schema, and RLS setup before deploying with a different database.

## Docker Compose topology

The development stack is defined in `docker-compose.yml` and includes:

- **Rails web app** and a separate **Sidekiq** worker.
- **PostgreSQL** for persistent application data and **Redis** for Sidekiq, cache, and temporary search state.
- **Three SearXNG instances** and **three Tor SOCKS5 proxy instances** in the supplied configuration.
- **YaCy**, **4get**, and **DeGoog** search services.
- A JavaScript build watcher and a Tailwind CSS watcher for development.

The search services are separate containers, but the application coordinates them through its search collector adapters. They are not independent product microservices with separate application databases.

## Getting started

### Requirements

- Docker Engine
- Docker Compose v2 (`docker compose`)
- Network access to pull the application and search-service images

### Run the development stack

```bash
git clone https://github.com/yurazinko/brute-force-finder-app.git
cd brute-force-finder-app
docker compose up --build
```

The development image installs the Ruby and JavaScript dependencies. When the Rails server starts, the container entrypoint runs `bin/rails db:prepare`. The Compose stack starts the database, Redis, search providers, web process, Sidekiq worker, and asset watchers.

Open [http://localhost:3000](http://localhost:3000). Create an account to use saved campaigns, target management, the persistent results inbox, analytics, and data transfer. Quick Search is also available from the main page.

Run this command once after the first launch to set up automatic container updates.

```bash
bin/install-container-updater-cron
```

To inspect application and worker logs:

```bash
docker compose logs -f app sidekiq
```

To stop the stack while keeping its named data volumes:

```bash
docker compose down
```

`docker compose down -v` also removes the PostgreSQL, Redis, and YaCy volumes; use it only when you intend to delete local data.

## Rails Console & Database Access

Due to PostgreSQL Row-Level Security (RLS) enforcement, console sessions requiring direct table access across tenants should run under the superuser account:

```bash
docker-compose run -e DATABASE_URL="postgres://postgres:password@db:5432/brute_force_finder_app_development" -e RAILS_ENV=development app bundle exec rails c
```

## Tests and code quality

Run the browser-driven system specs with the project's wrapper. It sets `RAILS_ENV=test` and uses Redis database 15 to keep test state separate from the development Sidekiq/Quick Search database:

```bash
docker compose run --rm app bin/test-system
```

Run a specific system spec or example by passing an RSpec path:

```bash
docker compose run --rm app bin/test-system spec/system/searches_spec.rb
```

Run the non-system specs, lint, and security checks:

```bash
docker compose run --rm -e RAILS_ENV=test app bin/rails db:test:prepare
docker compose run --rm -e RAILS_ENV=test app bundle exec rspec \
  --exclude-pattern 'spec/system/**/*_spec.rb'

docker compose run --rm app bin/rubocop
docker compose run --rm app bin/brakeman --no-pager
docker compose run --rm app bin/bundler-audit
```

The GitHub Actions workflow runs Ruby security scans, JavaScript dependency auditing, RuboCop, non-system specs, and browser-driven system specs with Chrome.

## Deployment note

The repository includes a production Dockerfile and a Kamal configuration template, but the Docker Compose topology is the documented development environment. The production database configuration currently is to be configured. Do not treat `docker compose up` as a production deployment recipe.

## License

This project is distributed under the [GNU Affero General Public License v3.0](LICENSE.md).
