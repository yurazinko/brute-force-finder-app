# frozen_string_literal: true

require "rails_helper"

RSpec.describe SearchEngines::ResultsCollector, type: :service do
  let(:provider_urls) do
    suffix = SecureRandom.hex(5)
    {
      degoog: "http://degoog-#{suffix}.example.test",
      yacy: "http://yacy-#{suffix}.example.test:8090",
      searxng: "http://searxng-#{suffix}.example.test:8080",
      fourget: "http://fourget-#{suffix}.example.test"
    }
  end
  let(:result_url) { "https://jobs.example.test/roles/ruby-developer" }

  around do |example|
    original_values = provider_environment.keys.index_with do |key|
      ENV.fetch(key, nil)
    end
    configure_provider_urls
    clear_provider_pools
    example.run
  ensure
    clear_provider_pools
    restore_provider_environment(original_values)
  end

  it "calls every real provider collector and deduplicates results by URL" do
    stub_provider_endpoints

    response = described_class.call('"Ruby" "developer"')

    expect(response).to include(success: true, failed_engines: ["bing"], error: nil)
    expect(response.fetch(:data)).to contain_exactly(
      hash_including(
        url: result_url,
        title: "Ruby developer role",
        engine: "Degoog/google"
      )
    )
    expect(
      stub_request(:get, "#{provider_urls.fetch(:degoog)}/api/extensions")
        .with(query: { type: "engine" })
    ).to have_been_requested.once
    expect(stub_request(:post, "#{provider_urls.fetch(:degoog)}/api/search"))
      .to have_been_requested.once
    expect(stub_search_engine_request(:get, "#{provider_urls.fetch(:yacy)}/yacysearch.json"))
      .to have_been_requested.once
    expect(stub_search_engine_request(:get, "#{provider_urls.fetch(:searxng)}/search"))
      .to have_been_requested.once
    expect(stub_search_engine_request(:get, "#{provider_urls.fetch(:fourget)}/api/v1/web"))
      .to have_been_requested.once
  end

  it "returns a structured failure when every real provider rejects the request" do
    stub_provider_failures

    response = described_class.call('"Ruby" "developer"')

    expect(response).to include(success: false, data: [])
    expect(response.fetch(:error)).to be_present
    expect(stub_request(:post, "#{provider_urls.fetch(:degoog)}/api/search"))
      .to have_been_requested.times(3)
    expect(stub_search_engine_request(:get, "#{provider_urls.fetch(:yacy)}/yacysearch.json"))
      .to have_been_requested.once
    expect(stub_search_engine_request(:get, "#{provider_urls.fetch(:searxng)}/search"))
      .to have_been_requested.once
    expect(stub_search_engine_request(:get, "#{provider_urls.fetch(:fourget)}/api/v1/web"))
      .to have_been_requested.once
  end

  private

  def provider_environment
    {
      "DEGOOG_URLS" => provider_urls.fetch(:degoog),
      "YACY_PEER_URLS" => provider_urls.fetch(:yacy),
      "SEARXNG_URLS" => provider_urls.fetch(:searxng),
      "FOURGET_URLS" => provider_urls.fetch(:fourget)
    }
  end

  def configure_provider_urls
    provider_environment.each { |key, value| ENV[key] = value }
  end

  def restore_provider_environment(values)
    values.each do |key, value|
      value.nil? ? ENV.delete(key) : ENV[key] = value
    end
  end

  def clear_provider_pools
    keys = %w[
      degoog:pool degoog:pool:synced degoog:pool:lock
      fourget:pool fourget:pool:synced fourget:pool:lock
      searxng:pool searxng:pool:synced searxng:pool:lock
      yacy:peers_pool yacy:peers_pool:synced yacy:peers_pool:lock
    ]
    SearchEngines::REDIS_POOL.with { |redis| redis.del(*keys) }
  end

  def stub_provider_endpoints
    stub_degoog_endpoints
    stub_yacy_endpoint
    stub_searxng_endpoint
    stub_fourget_endpoint
  end

  def stub_provider_failures
    stub_request(:get, "#{provider_urls.fetch(:degoog)}/api/extensions")
      .with(query: { type: "engine" })
      .to_return(status: 200, body: { engines: [] }.to_json)
    stub_request(:post, "#{provider_urls.fetch(:degoog)}/api/search").to_return(status: 401)
    stub_search_engine_request(:get, "#{provider_urls.fetch(:yacy)}/yacysearch.json").to_return(status: 503)
    stub_search_engine_request(:get, "#{provider_urls.fetch(:searxng)}/search").to_return(status: 429)
    stub_search_engine_request(:get, "#{provider_urls.fetch(:fourget)}/api/v1/web").to_return(status: 429)
  end

  def stub_degoog_endpoints
    stub_request(:get, "#{provider_urls.fetch(:degoog)}/api/extensions")
      .with(query: { type: "engine" })
      .to_return(status: 200, body: { engines: [] }.to_json)
    stub_request(:post, "#{provider_urls.fetch(:degoog)}/api/search").to_return(
      status: 200,
      body: { results: [provider_result(source: "google")] }.to_json
    )
  end

  def stub_yacy_endpoint
    stub_search_engine_request(:get, "#{provider_urls.fetch(:yacy)}/yacysearch.json").to_return(
      status: 200,
      body: {
        channels: [{ items: [{ link: result_url, title: "Ruby developer role",
                               description: "Ruby role from YaCy" }] }]
      }.to_json
    )
  end

  def stub_searxng_endpoint
    stub_search_engine_request(:get, "#{provider_urls.fetch(:searxng)}/search").to_return(
      status: 200,
      body: { results: [provider_result(engine: "google")], unresponsive_engines: ["bing"] }.to_json
    )
  end

  def stub_fourget_endpoint
    stub_search_engine_request(:get, "#{provider_urls.fetch(:fourget)}/api/v1/web").to_return(
      status: 200,
      body: { status: "ok", web: [provider_result(desc: "Ruby role from 4get")] }.to_json
    )
  end

  def provider_result(**attributes)
    {
      url: result_url,
      title: "Ruby developer role",
      content: "Ruby role from provider"
    }.merge(attributes)
  end
end
