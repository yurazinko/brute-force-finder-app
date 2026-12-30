# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::PageFetchCookieJar, type: :service do
  let(:jar) { described_class.new }
  let(:request_uri) { URI("https://jobs.example.com/search/results") }

  def response_with_cookies(*headers)
    raw_response = Struct.new(:fields) do
      def get_fields(name)
        fields[name]
      end
    end.new({ "set-cookie" => headers })
    Struct.new(:response).new(raw_response)
  end

  it "reuses same-host cookies on subsequent requests" do
    jar.absorb(response_with_cookies("session=abc123; Path=/; HttpOnly; Secure"), request_uri)

    expect(jar.header_for(URI("https://jobs.example.com/jobs/42"))).to eq("session=abc123")
  end

  it "does not send secure cookies over plain HTTP or to another host" do
    jar.absorb(response_with_cookies("session=abc123; Path=/; Secure"), request_uri)

    expect(jar.header_for(URI("http://jobs.example.com/jobs/42"))).to be_nil
    expect(jar.header_for(URI("https://apply.example.com/jobs/42"))).to be_nil
  end

  it "honours cookie paths" do
    jar.absorb(response_with_cookies("search=token; Path=/search"), request_uri)

    expect(jar.header_for(URI("https://jobs.example.com/search/next"))).to eq("search=token")
    expect(jar.header_for(URI("https://jobs.example.com/jobs/42"))).to be_nil
  end

  it "does not accept a cookie domain unrelated to the response host" do
    jar.absorb(response_with_cookies("session=abc; Domain=other.example; Path=/"), request_uri)

    expect(jar.header_for(URI("https://jobs.example.com/jobs/42"))).to be_nil
  end

  it "removes a cookie when the server sends Max-Age=0" do
    jar.absorb(response_with_cookies("session=abc; Path=/"), request_uri)
    jar.absorb(response_with_cookies("session=; Path=/; Max-Age=0"), request_uri)

    expect(jar.header_for(URI("https://jobs.example.com/jobs/42"))).to be_nil
  end
end
