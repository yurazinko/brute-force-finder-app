# frozen_string_literal: true

module YacySearchEngineHttpHelpers
  private

  def stub_search_engine_request(method, url)
    endpoint = URI.parse(url)
    port_pattern = endpoint.port == endpoint.default_port ? "(?::#{endpoint.default_port})?" : ":#{endpoint.port}"
    address = "#{endpoint.scheme}://#{endpoint.host}"
    matcher = /\A#{Regexp.escape(address)}#{port_pattern}#{Regexp.escape(endpoint.path)}(?:\?.*)?\z/
    stub_request(method, matcher)
  end

  def stub_yacy_response(host, result_url)
    items = if result_url.present?
              [{ link: result_url, title: "Ruby developer role",
                 description: "A Ruby developer position" }]
            else
              []
            end
    stub_search_engine_request(:get, "#{host}/yacysearch.json").to_return(
      status: 200,
      body: { channels: [{ items: items }] }.to_json
    )
  end
end

module SearchEngineProviderResponseHelpers
  include YacySearchEngineHttpHelpers

  private

  def stub_search_engine_responses(hosts, result_url, degoog_status)
    stub_degoog_response(hosts.fetch(:degoog), result_url, degoog_status)
    stub_yacy_response(hosts.fetch(:yacy), result_url)
    stub_fourget_response(hosts.fetch(:fourget), result_url)
    stub_searxng_response(hosts.fetch(:searxng), result_url)
  end

  def stub_degoog_response(host, result_url, status)
    stub_request(:get, "#{host}/api/extensions")
      .with(query: { type: "engine" })
      .to_return(status: 200, body: { engines: [] }.to_json)
    stub_request(:post, "#{host}/api/search").to_return(
      status: status,
      body: {
        results: provider_result_payload(result_url, source: "google")
      }.to_json
    )
  end

  def stub_fourget_response(host, result_url)
    stub_search_engine_request(:get, "#{host}/api/v1/web").to_return(
      status: 200,
      body: {
        status: "ok",
        web: provider_result_payload(result_url, description_key: :desc)
      }.to_json
    )
  end

  def stub_searxng_response(host, result_url)
    stub_search_engine_request(:get, "#{host}/search").to_return(
      status: 200,
      body: {
        results: provider_result_payload(result_url, engine: "google")
      }.to_json
    )
  end

  def provider_result_payload(result_url, **attributes)
    return [] if result_url.blank?

    defaults = {
      url: result_url,
      title: "Ruby developer role",
      content: "A Ruby developer position on the engineering team"
    }
    defaults[:desc] = defaults.delete(:content) if attributes.delete(:description_key) == :desc
    [defaults.merge(attributes)]
  end
end

module SearchEngineHttpHelpers
  include SearchEngineProviderResponseHelpers

  ENGINE_ENV_KEYS = %w[DEGOOG_URLS FOURGET_URLS SEARXNG_URLS YACY_PEER_URLS].freeze
  ENGINE_POOL_KEYS = %w[
    degoog:pool degoog:pool:synced degoog:pool:lock
    fourget:pool fourget:pool:synced fourget:pool:lock
    searxng:pool searxng:pool:synced searxng:pool:lock
    yacy:peers_pool yacy:peers_pool:synced yacy:peers_pool:lock
  ].freeze

  def with_stubbed_search_engine_apis(result_url:, degoog_status: 200)
    hosts = search_engine_hosts
    previous_values = ENGINE_ENV_KEYS.index_with { |key| ENV.fetch(key, nil) }
    configure_search_engine_hosts(hosts)
    clear_search_engine_pools
    stub_search_engine_responses(hosts, result_url, degoog_status)

    yield hosts
  ensure
    clear_search_engine_pools
    restore_search_engine_environment(previous_values) if previous_values
  end

  private

  def search_engine_hosts
    suffix = SecureRandom.hex(5)
    {
      degoog: "https://degoog-#{suffix}.example.test",
      fourget: "https://fourget-#{suffix}.example.test",
      searxng: "https://searxng-#{suffix}.example.test",
      yacy: "http://yacy-#{suffix}.example.test:8090"
    }
  end

  def configure_search_engine_hosts(hosts)
    ENV["DEGOOG_URLS"] = hosts.fetch(:degoog)
    ENV["FOURGET_URLS"] = hosts.fetch(:fourget)
    ENV["SEARXNG_URLS"] = hosts.fetch(:searxng)
    ENV["YACY_PEER_URLS"] = hosts.fetch(:yacy)
  end

  def clear_search_engine_pools
    SearchEngines::REDIS_POOL.with { |redis| redis.del(*ENGINE_POOL_KEYS) }
  end

  def restore_search_engine_environment(previous_values)
    previous_values.each do |key, value|
      value.nil? ? ENV.delete(key) : ENV[key] = value
    end
  end
end

RSpec.configure do |config|
  config.include SearchEngineHttpHelpers, type: :system
  config.include SearchEngineHttpHelpers, type: :service
end
