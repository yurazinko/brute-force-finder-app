# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::PreviewCandidateDetector, type: :service do
  it "returns true when any query keyword group has a match in the preview" do
    expect(described_class.call(
             "A footer widget happens to mention Rails roles",
             [%w[ruby], %w[rails developer]]
           )).to be(true)
  end

  it "matches case-insensitively and supports multi-word query phrases" do
    expect(described_class.call(
             "Recommended reading: RUBY ON RAILS",
             [["ruby on rails"]]
           )).to be(true)
  end

  it "returns false when the preview does not contain any query keyword" do
    expect(described_class.call(
             "A general article about cooking and travel",
             [%w[ruby], %w[developer]]
           )).to be(false)
  end

  it "does not treat a short keyword as a substring inside an unrelated word" do
    expect(described_class.call("Google publishes search results", [["go"]])).to be(false)
    expect(described_class.call("Go is mentioned as a standalone term", [["go"]])).to be(true)
  end

  it "retains partial hints because the real page must satisfy every query group" do
    expect(described_class.call("Ruby only", [%w[ruby], %w[developer]])).to be(true)
    expect(described_class.call("Developer only", [%w[ruby], %w[developer]])).to be(true)
  end

  it "returns false for blank previews and empty keyword groups" do
    expect(described_class.call("", [%w[ruby]])).to be(false)
    expect(described_class.call("Ruby developer", [])).to be(false)
  end

  it "does not scan unbounded preview content" do
    preview = "#{'x' * described_class::MAX_PREVIEW_CHARACTERS} ruby"

    expect(described_class.call(preview, [%w[ruby]])).to be(false)
  end
end
