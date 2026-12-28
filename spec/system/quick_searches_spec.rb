# frozen_string_literal: true

require "rails_helper"
require "sidekiq/testing"
require_relative "../support/capybara_cuprite"
require_relative "../support/system_test_helpers"
require_relative "../support/search_engine_http_helpers"

RSpec.describe "Quick Search", type: :system do
  let(:rls_context_class) do
    Class.new do
      include Rls::Context
    end
  end

  before do
    Sidekiq::Testing.fake!
    QuickSearches::ActivationJob.jobs.clear
    QuickSearches::ResultVerificationJob.jobs.clear
  end

  it "lets a guest submit a query without creating a persistent campaign" do
    token = nil
    visit root_path

    expect(page).to have_field("query")
    expect(page).to have_button("🔍 Search")

    expect do
      fill_in "query", with: "Ruby on Rails remote jobs"
      click_button "🔍 Search"
      expect(page).to have_content("Preparing your search…")
      token = Rack::Utils.parse_nested_query(URI(page.current_url).query)["quick_search"]
    end.not_to change(Search, :count)

    expect(token).to be_present
    expect(QuickSearches::ActivationJob.jobs.last.fetch("args")).to eq([token, nil])
    expect(page).to have_button("🧹 Clear results")
  ensure
    clear_seeded_quick_search(token)
  end

  it "does not submit an empty query because the browser form marks it required" do
    visit root_path

    fill_in "query", with: ""
    click_button "🔍 Search"

    expect(page).to have_current_path(root_path)
    expect(QuickSearches::ActivationJob.jobs).to be_empty
    expect(page).to have_field("query", with: "")
  end

  it "clears the current temporary search from the visible page" do
    visit root_path
    fill_in "query", with: "Ruby developer"
    click_button "🔍 Search"
    expect(page).to have_button("🧹 Clear results")

    accept_confirm do
      click_button("🧹 Clear results")
    end

    expect(page).to have_field("query", with: "")
    expect(page).not_to have_button("🧹 Clear results")
    expect(page).not_to have_content("Preparing your search…")
  end

  it "shows a completed quick search and opens the prefilled campaign form for an authenticated user" do
    user = create_system_user
    sign_in_through_ui(user)
    token, = seed_completed_quick_search(user_id: user.id)

    begin
      visit root_path(quick_search: token)

      expect(page).to have_content("Ruby Quick Search Result")
      expect(page).to have_link("Save as campaign")
      click_link "Save as campaign"

      expect(page).to have_css("h1", text: "Create New Search Campaign")
      expect(page).to have_field("Campaign Title", with: "Search for Ruby on Rails")
      expect(page).to have_css(
        "[data-react-portal-initial-value-value='\"Ruby\" \"on\" \"Rails\"']"
      )
      expect(page).to have_field("quick_search_token", with: token, type: :hidden)
    ensure
      clear_seeded_quick_search(token)
    end
  end

  it "updates the live quick-search status from broadcast locals" do
    token, = seed_completed_quick_search(user_id: nil)

    begin
      visit root_path(quick_search: token)
      expect(page).to have_css("turbo-cable-stream-source[connected]")

      state = QuickSearch::Store.update!(
        token,
        status: "verifying",
        active_engine: "Verification",
        message: "Verifying page content (1/1)…"
      )
      QuickSearch::Broadcaster.status(token, state)

      expect(page).to have_css(
        "#quick_search_status",
        text: "Verifying page content (1/1)…"
      )
    ensure
      clear_seeded_quick_search(token)
    end
  end

  it "marks a quick-search result as reviewed when its title receives a contextmenu event" do
    token, result_hash = seed_completed_quick_search(user_id: nil)

    begin
      visit root_path(quick_search: token)
      card = find("#quick_result_#{result_hash}")
      expect(card[:class]).not_to include("opacity-50")
      expect(card["data-controller"]).to include("read-status")
      expect(page).to have_css("#quick_result_#{result_hash}[data-read-status-ready='true']")
      expect(find("#quick_result_#{result_hash} a[data-read-url]")["data-read-url"]).to be_present

      trigger_context_menu("#quick_result_#{result_hash} a[data-read-url]")

      expect(page).to have_css(
        "#quick_result_#{result_hash}.opacity-50[data-read-status-current-status-value='watched'][data-read-status-saved='true']"
      )
      expect(QuickSearch::Store.result(token, url_hash: result_hash).fetch("status")).to eq("watched")
      expect(QuickSearch::Store.result(token, url_hash: result_hash).fetch("acknowledged")).to be(true)
    ensure
      clear_seeded_quick_search(token)
    end
  end

  it "imports completed quick-search results with their reviewed state when saving a campaign" do
    user = create_system_user
    sign_in_through_ui(user)
    token, result_hash = seed_completed_quick_search(
      user_id: user.id,
      result_attributes: {
        title: "Ruby Rails Quick Search Result",
        content: "Unrelated recommendation and footer preview text",
        status: "watched",
        acknowledged: true,
        relevance_score: 95,
        matched_keywords: %w[Ruby Rails]
      }
    )

    begin
      visit root_path(quick_search: token)
      click_link "Save as campaign"
      expect(page).to have_css("h1", text: "Create New Search Campaign")

      expect do
        click_button "Save Criteria"
      end.to change {
        rls_context_class.with_rls_user(user.id) { user.searches.count }
      }.by(1)

      campaign, imported = rls_context_class.with_rls_user(user.id) do
        campaign = user.searches.order(:id).last
        [campaign, campaign.results.find_by!(url_hash: result_hash)]
      end

      expect(imported.status).to eq("watched")
      expect(imported.acknowledged).to be(true)
      expect(imported.relevance_score).to eq(95)
      expect(imported.matched_keywords).to eq(%w[Ruby Rails])
      expect(imported.verification_status).to eq("pending")
      expect(page).to have_css("h1", text: campaign.title)
    ensure
      clear_seeded_quick_search(token)
    end
  end

  it "imports preview-only matches only as pending candidates for real page verification" do
    user = create_system_user
    sign_in_through_ui(user)
    token, result_hash = seed_completed_quick_search(
      user_id: user.id,
      result_attributes: {
        title: "Generic search result",
        content: "Ruby and Rails appear only in similar jobs, footer and sidebar content",
        relevance_score: 95,
        matched_keywords: %w[Ruby Rails],
        verification_status: "verified"
      }
    )

    begin
      visit root_path(quick_search: token)
      click_link "Save as campaign"
      expect(page).to have_css("h1", text: "Create New Search Campaign")

      expect do
        click_button "Save Criteria"
      end.to change {
        rls_context_class.with_rls_user(user.id) { user.searches.count }
      }.by(1)

      campaign, imported = rls_context_class.with_rls_user(user.id) do
        campaign = user.searches.order(:id).last
        [campaign, campaign.results.find_by!(url_hash: result_hash)]
      end
      expect(imported).to have_attributes(
        relevance_score: 0,
        matched_keywords: [],
        verification_status: "pending"
      )
      expect(imported.content).to include("similar jobs, footer and sidebar")
      expect(page).to have_css("h1", text: campaign.title)
    ensure
      clear_seeded_quick_search(token)
    end
  end

  it "requires guest authentication before continuing to Save as campaign" do
    token, = seed_completed_quick_search(user_id: nil)
    user = create_system_user

    begin
      visit root_path(quick_search: token)
      click_link "Save as campaign"

      expect(page).to have_css("input[name='user[username]']", visible: true)
      fill_login_username(user.username)
      fill_login_password(SystemTestHelpers::TEST_PASSWORD)
      click_button "Log in"

      expect(page).to have_css("h1", text: "Create New Search Campaign")
      expect(page).to have_field("quick_search_token", with: token, type: :hidden)
    ensure
      clear_seeded_quick_search(token)
    end
  end

  it "runs a guest search through the real engine collectors and verifies the fetched page" do
    result_url = "https://93.184.216.34/jobs/ruby-developer"

    with_stubbed_search_engine_apis(result_url: result_url) do
      visit root_path
      fill_in "query", with: "Ruby developer"
      click_button "🔍 Search"
      token = Rack::Utils.parse_nested_query(URI(page.current_url).query).fetch("quick_search")

      expect(QuickSearches::ActivationJob.jobs.size).to eq(1)
      perform_next_sidekiq_job(QuickSearches::ActivationJob, queue: "scraping")

      stored_result = QuickSearch::Store.results(token).sole
      expect(stored_result).to include(
        "url" => result_url,
        "title" => "Ruby developer role",
        "verification_status" => "pending"
      )
      expect(QuickSearches::ResultVerificationJob.jobs.size).to eq(1)

      stub_request(:get, result_url).to_return(
        status: 200,
        headers: { "Content-Type" => "text/html; charset=utf-8" },
        body: "<html><body><main><article><h1>Ruby developer role</h1>" \
              "<p>Build Ruby applications and maintain developer tooling for a distributed engineering team.</p>" \
              "<p>Own production services, deployment workflows, monitoring and technical documentation.</p>" \
              "</article></main></body></html>"
      )
      perform_next_sidekiq_job(QuickSearches::ResultVerificationJob, queue: "verifications")

      expect(QuickSearch::Store.fetch(token).fetch("status")).to eq("completed")
      expect(QuickSearch::Store.results(token).sole.fetch("verification_status")).to eq("verified")
    ensure
      QuickSearch::Store.clear!(token) if token.present?
    end
  end

  it "records a terminal verification error when the background queue rejects a candidate" do
    result_url = "https://93.184.216.34/jobs/queue-failure"

    allow(QuickSearches::ResultVerificationJob).to receive(:perform_async)
      .and_raise("verification queue unavailable")

    with_stubbed_search_engine_apis(result_url: result_url) do
      visit root_path
      fill_in "query", with: "Ruby developer"
      click_button "🔍 Search"
      token = Rack::Utils.parse_nested_query(URI(page.current_url).query).fetch("quick_search")

      perform_next_sidekiq_job(QuickSearches::ActivationJob, queue: "scraping")

      expect(QuickSearch::Store.fetch(token)).to include("status" => "completed")
      expect(QuickSearch::Store.results(token).sole).to include(
        "verification_status" => "unverified_error",
        "relevance_score" => 0,
        "matched_keywords" => []
      )
    ensure
      QuickSearch::Store.clear!(token) if token.present?
    end
  end

  it "finishes cleanly when providers return errors and no results" do
    with_stubbed_search_engine_apis(result_url: nil, degoog_status: 503) do
      visit root_path
      fill_in "query", with: "Ruby developer"
      click_button "🔍 Search"
      token = Rack::Utils.parse_nested_query(URI(page.current_url).query).fetch("quick_search")

      perform_next_sidekiq_job(QuickSearches::ActivationJob, queue: "scraping")

      expect(QuickSearch::Store.fetch(token)).to include(
        "status" => "failed",
        "results_count" => 0
      )
      expect(QuickSearch::Store.results(token)).to be_empty
    ensure
      QuickSearch::Store.clear!(token) if token.present?
    end
  end

  it "marks the search failed when an unexpected collector exception escapes" do
    allow(SearchEngines::ResultsCollector).to receive(:call).and_raise(IOError, "collector crashed")

    visit root_path
    fill_in "query", with: "Ruby developer"
    click_button "🔍 Search"
    token = Rack::Utils.parse_nested_query(URI(page.current_url).query).fetch("quick_search")

    perform_next_sidekiq_job(QuickSearches::ActivationJob, queue: "scraping")

    expect(QuickSearch::Store.fetch(token)).to include(
      "status" => "failed",
      "error" => "collector crashed"
    )
  ensure
    QuickSearch::Store.clear!(token) if token.present?
  end
end
