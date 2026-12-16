# frozen_string_literal: true

require "rails_helper"

RSpec.describe SearchCampaigns::QuickSearchResultsImporter, type: :service do
  let(:user) { create(:user) }
  let(:search) { create(:search, user: user, title: "Imported campaign", query_conditions: "ruby") }
  let(:token) { "a" * 32 }
  let(:quick_search) { { "status" => "completed", "user_id" => nil } }
  let(:records) do
    [
      {
        "url" => "https://example.com/job",
        "url_hash" => "job-hash",
        "title" => "Ruby developer",
        "content" => "Ruby role",
        "engine" => "SearXNG",
        "status" => "watched",
        "acknowledged" => true,
        "relevance_score" => 88,
        "matched_keywords" => ["stale-preview-keyword"],
        "verification_status" => "verified",
        "created_at" => 1.hour.ago.iso8601
      }
    ]
  end

  before do
    allow(QuickSearch::Store).to receive(:fetch).with(token).and_return(quick_search)
    allow(QuickSearch::Store).to receive(:results).with(token).and_return(records)
    allow(Results::VerificationJob).to receive(:enqueue_after_commit)
  end

  it "re-ranks results against the campaign query and imports them as pending" do
    expect do
      expect(described_class.new(search: search, token: token).call).to eq(1)
    end.to change(search.results, :count).by(1)

    imported = search.results.find_by!(url_hash: "job-hash")
    expect(imported.status).to eq("watched")
    expect(imported.acknowledged).to be(true)
    expect(imported.relevance_score).to eq(88)
    expect(imported.matched_keywords).to eq(["Ruby"])
    expect(imported.verification_status).to eq("pending")
    expect(Results::VerificationJob).to have_received(:enqueue_after_commit).with([imported.id], user.id)
  end

  it "excludes individually quoted stop words from imported matched keywords" do
    search.update!(query_conditions: '"Ruby" "on" "Rails"')
    allow(QuickSearch::Store).to receive(:results).with(token).and_return([
                                                                            records.first.merge(
                                                                              "title" => "Ruby on Rails developer",
                                                                              "content" => "Ruby on Rails role",
                                                                              "relevance_score" => 95
                                                                            )
                                                                          ])

    expect(described_class.new(search: search, token: token).call).to eq(1)

    imported = search.results.find_by!(url_hash: "job-hash")
    expect(imported.matched_keywords).to eq(%w[Ruby Rails])
    expect(imported.verification_status).to eq("pending")
  end

  it "does not persist standalone stop words from quoted campaign tags as matched keywords" do
    search.update!(query_conditions: '"Ruby" "on" "Rails"')
    allow(QuickSearch::Store).to receive(:results).with(token).and_return([
                                                                            records.first.merge(
                                                                              "title" => "Ruby on Rails developer",
                                                                              "content" => "Ruby on Rails role",
                                                                              "relevance_score" => 95
                                                                            )
                                                                          ])

    expect(described_class.new(search: search, token: token).call).to eq(1)

    imported = search.results.find_by!(url_hash: "job-hash")
    expect(imported.matched_keywords).to eq(%w[Ruby Rails])
    expect(imported.verification_status).to eq("pending")
  end

  it "preserves matched keyword casing from title and URL without consulting preview content" do
    search.update!(query_conditions: '"Ruby" "on" "Rails"')
    allow(QuickSearch::Store).to receive(:results).with(token).and_return([
                                                                            records.first.merge(
                                                                              "title" => "Ruby on Rails developer",
                                                                              "content" => "rUbY rAiLs in unrelated recommendations",
                                                                              "relevance_score" => 95
                                                                            )
                                                                          ])

    expect(described_class.new(search: search, token: token).call).to eq(1)

    imported = search.results.find_by!(url_hash: "job-hash")
    expect(imported.matched_keywords).to eq(%w[Ruby Rails])
    expect(imported.relevance_score).to eq(95)
    expect(imported.verification_status).to eq("pending")
  end

  it "never raises the preview score when the campaign query is less specific" do
    search.update!(query_conditions: "ruby remote")

    expect(described_class.new(search: search, token: token).call).to eq(1)

    imported = search.results.find_by!(url_hash: "job-hash")
    expect(imported.relevance_score).to eq(50)
    expect(imported.verification_status).to eq("pending")
    expect(imported.matched_keywords).to eq(["Ruby"])
  end

  it "imports a preview-only match as a neutral pending page-verification candidate" do
    allow(QuickSearch::Store).to receive(:results).with(token).and_return([
                                                                            records.first.merge(
                                                                              "title" => "Generic search result",
                                                                              "content" => "Ruby appears in an unrelated recommendation widget",
                                                                              "relevance_score" => 95,
                                                                              "matched_keywords" => ["Ruby"],
                                                                              "verification_status" => "verified"
                                                                            )
                                                                          ])

    expect(described_class.new(search: search, token: token).call).to eq(1)

    imported = search.results.find_by!(url_hash: "job-hash")
    expect(imported).to have_attributes(
      relevance_score: 0,
      matched_keywords: [],
      verification_status: "pending"
    )
    expect(Results::VerificationJob).to have_received(:enqueue_after_commit).with([imported.id], user.id)
  end

  it "does not import a result whose preview only matches the previous quick-search query" do
    search.update!(query_conditions: "rails")

    expect do
      expect(described_class.new(search: search, token: token).call).to eq(0)
    end.not_to change(search.results, :count)

    expect(Results::VerificationJob).not_to have_received(:enqueue_after_commit)
  end

  it "does not import a quick search that has not completed" do
    allow(QuickSearch::Store).to receive(:fetch).with(token).and_return(quick_search.merge("status" => "verifying"))

    expect do
      expect(described_class.new(search: search, token: token).call).to be_nil
    end.not_to change(search.results, :count)
  end

  it "does not import results owned by a different signed-in user" do
    allow(QuickSearch::Store).to receive(:fetch).with(token).and_return(quick_search.merge("user_id" => user.id + 1))

    expect do
      expect(described_class.new(search: search, token: token).call).to be_nil
    end.not_to change(search.results, :count)
  end
end
