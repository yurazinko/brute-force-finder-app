# frozen_string_literal: true

require "rails_helper"

RSpec.describe SearchEngines::Fourget::Api::TorClient, type: :service do
  let(:query) { 'site:indeed.com/viewjob "ruby"' }
  let(:urls_env) { "http://fourget_1:80,http://fourget_2:80" }
  let(:instance1) { "http://fourget_1:80" }
  let(:instance2) { "http://fourget_2:80" }

  let(:redis) { Redis.new(url: ENV.fetch("REDIS_URL", "redis://redis:6379/1")) }

  before do
    allow(Redis).to receive(:new).and_return(redis)
    redis.flushdb

    stub_const("ENV", ENV.to_h.merge("FOURGET_URLS" => urls_env))
    allow(Rails.logger).to receive(:error)
    allow(Rails.logger).to receive(:warn)
    allow(Rails.logger).to receive(:info)
  end

  after do
    redis.flushdb
  end

  describe ".search" do
    it "instantiates the client and calls execute" do
      client_instance = instance_double(described_class, execute: { success: true, data: [] })
      allow(described_class).to receive(:new).with(query, {}).and_return(client_instance)

      described_class.search(query)

      expect(client_instance).to have_received(:execute)
    end
  end

  describe "#execute" do
    context "when query is blank" do
      it "returns success immediately without checking Redis or making HTTP requests" do
        client = described_class.new("   ")

        expect(client.execute).to eq({ data: [], success: true })
        expect(WebMock).not_to have_requested(:get, /.*/)
      end
    end

    context "when the request is successful (status 200)" do
      let(:mock_response_body) do
        {
          "status" => "ok",
          "npt" => "token123",
          "web" => [
            { "url" => "https://indeed.com/viewjob?id=1",
              "title" => "Ruby Developer",
              "desc" => "Ctx" },
            { "url" => "https://indeed.com/viewjob?id=2",
              "title" => "Senior RoR Engineer",
              "description" => "Ctx" },
            { "url" => "https://indeed.com/viewjob?id=1",
              "title" => "Duplicate",
              "desc" => "Ctx" }
          ]
        }.to_json
      end

      before do
        stub_request(:get, %r{fourget_\d:80/api/v1/web})
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_return(status: 200, body: mock_response_body)
      end

      it "sanitizes the query and returns unique results with npt" do
        expected_result = {
          success: true,
          data: [
            { url: "https://indeed.com/viewjob?id=1",
              title: "Ruby Developer",
              content: "Ctx",
              engine: "4get" },
            { url: "https://indeed.com/viewjob?id=2",
              title: "Senior RoR Engineer",
              content: "Ctx",
              engine: "4get" }
          ],
          npt: "token123"
        }

        expect(described_class.new(query).execute).to eq(expected_result)
        expect(WebMock).to(have_requested(:get, %r{fourget_\d:80/api/v1/web}).with do |request|
          request.headers["User-Agent"] == RequestIdentity.user_agent &&
            request.headers["Accept"] == "application/json"
        end)
      end

      it "enforces unique SOCKS credentials per request for circuit isolation" do
        allow(SecureRandom).to receive(:hex).with(8).and_return("mockedauth123")
        allow(described_class).to receive(:get).and_call_original

        described_class.new(query).execute

        expect(described_class).to have_received(:get).with(
          anything,
          hash_including(socks_username: "mockedauth123", socks_password: "mockedauth123")
        )
      end
    end

    context "when Round-Robin and Circuit Breaker triage triggers" do
      it "cycles through instances via Round-Robin" do
        client = described_class.new(query)
        allow(client).to receive(:next_available_instance).and_return(instance1, instance2)

        stub_request(:get, "#{instance1}/api/v1/web")
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_raise(Timeout::Error)

        stub_request(:get, "#{instance2}/api/v1/web")
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_return(status: 200, body: { status: "ok", web: [] }.to_json)

        result = client.execute

        expect(result[:success]).to be(true)
        expect(redis.exists?("fourget:dead:#{instance1}")).to(satisfy { |v| v == true || v.to_i > 0 })
      end

      it "skips dead instances in the pool" do
        redis.setex("fourget:dead:#{instance1}", 60, "dead")

        stub_request(:get, "#{instance1}/api/v1/web")
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_return(status: 200, body: { status: "ok", web: [] }.to_json)

        stub_request(:get, "#{instance2}/api/v1/web")
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_return(status: 200, body: { status: "ok", web: [{ "url" => "https://ok.com" }] }.to_json)

        result = described_class.new(query).execute

        expect(result[:data]).to eq(
          [
            { url: "https://ok.com", title: nil, content: nil, engine: "4get" }
          ]
        )
        expect(WebMock).not_to have_requested(:get, "#{instance1}/api/v1/web")
      end

      it "returns an error if all instances in the pool are dead" do
        redis.setex("fourget:dead:#{instance1}", 60, "dead")
        redis.setex("fourget:dead:#{instance2}", 60, "dead")

        result = described_class.new(query).execute
        expect(result).to eq({ success: false, error: "All 4get instances are currently dead" })
      end
    end

    context "when hitting rate limits or captcha required (HTTP 429)" do
      it "marks the instance as dead, logs error, and retries with the next one" do
        client = described_class.new(query)
        allow(client).to receive(:next_available_instance).and_return(instance1, instance2)

        stub_request(:get, "#{instance1}/api/v1/web")
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_return(status: 429, headers: { "Retry-After" => "120" })

        stub_request(:get, "#{instance2}/api/v1/web")
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_return(status: 200, body: { status: "ok", web: [] }.to_json)

        result = client.execute

        expect(result[:success]).to be(true)
        expect(redis.exists?("fourget:dead:#{instance1}")).to(satisfy { |v| v == true || v.to_i > 0 })
        expect(redis.ttl("fourget:dead:#{instance1}")).to be_between(110, 120)
        expect(Rails.logger).to have_received(:error).with(%r{Rate limit / Captcha Pass required \(429\) hit on #{instance1}})
      end
    end

    context "when an instance denies access (HTTP 403)" do
      it "temporarily quarantines the refused instance and tries the next one" do
        client = described_class.new(query)
        allow(client).to receive(:next_available_instance).and_return(instance1, instance2)
        stub_request(:get, "#{instance1}/api/v1/web")
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_return(status: 403, body: "Forbidden")
        stub_request(:get, "#{instance2}/api/v1/web")
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_return(status: 200, body: { status: "ok", web: [] }.to_json)

        expect(client.execute[:success]).to be(true)
        expect(redis.exists?("fourget:dead:#{instance1}")).to be_truthy
      end
    end

    context "when a persistent network failure or max retries exhaust" do
      before do
        stub_request(:get, %r{fourget_\d:80/api/v1/web})
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_raise(Errno::ECONNREFUSED.new("Connection refused"))
      end

      it "exhausts all retries, marks instances dead, and returns fallback message" do
        result = described_class.new(query).execute

        expect(result).to eq({ success: false, error: "All 4get instances are currently dead" })
        expect(redis.exists?("fourget:dead:#{instance1}")).to(satisfy { |v| v == true || v.to_i > 0 })
        expect(redis.exists?("fourget:dead:#{instance2}")).to(satisfy { |v| v == true || v.to_i > 0 })
      end
    end

    context "when JSON parsing fails" do
      before do
        stub_request(:get, %r{fourget_\d:80/api/v1/web})
          .with(query: hash_including(s: 'site:indeed.com viewjob "ruby"'))
          .to_return(status: 200, body: "not-json")
      end

      it "exhausts retries and returns max attempts error" do
        result = described_class.new(query).execute

        expect(result).to eq({ error: "Failed after 3 attempts across multiple instances", success: false })
        expect(Rails.logger).to have_received(:error).with(%r{Malformed JSON from http://fourget_}).at_least(:once)
      end
    end
  end
end
