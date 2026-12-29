# frozen_string_literal: true

require "rails_helper"
require_relative "../support/capybara_cuprite"
require_relative "../support/system_test_helpers"
require "sidekiq/testing"

RSpec.describe "Results", type: :system do
  let!(:user) { create_system_user }
  let!(:search) do
    search, = create_system_campaign(user: user, title: "Results Workflow Campaign")
    search
  end
  let!(:target) { search.targets.first }

  before do
    Sidekiq::Testing.fake!
    Results::VerificationJob.jobs.clear
    sign_in_through_ui(user)
  end

  it "reveals below-threshold results through Turbo Streams without hiding the appended cards" do
    search.update!(relevance_mode: "strict")
    high_result = create_system_result(
      search: search,
      target: target,
      title: "High relevance result",
      relevance_score: 100,
      matched_keywords: %w[ruby developer]
    )
    below_threshold_result = create_system_result(
      search: search,
      target: target,
      title: "Below threshold result",
      relevance_score: 50,
      matched_keywords: ["ruby"],
      verification_status: "unverified_error"
    )

    expect(high_result.relevance_score).to eq(100)
    expect(below_threshold_result).to have_attributes(
      relevance_score: 50,
      verification_status: "unverified_error",
      matched_keywords: ["ruby"]
    )

    visit search_path(search)

    expect(page).to have_css("#result_#{high_result.id}")
    expect(page).not_to have_css("#result_#{below_threshold_result.id}")
    expect(page).to have_link("Show results below this threshold")
    expect(page).to have_css("#counter_unread", text: "1")

    current_path = page.current_path
    click_link "Show results below this threshold"

    expect(page).to have_current_path(current_path)
    expect(page).to have_css("#result_#{below_threshold_result.id}", text: "Below threshold result")
    expect(page).to have_css("#result_#{high_result.id}", text: "High relevance result")
    expect(page).to have_css("#counter_unread", text: "2")
    expect(page).not_to have_link("Show results below this threshold")
  end

  it "verifies a campaign result through the real fetcher and background job" do
    result = create_system_result(
      search: search,
      target: target,
      title: "Pending Ruby developer result",
      relevance_score: 0,
      matched_keywords: [],
      verification_status: "pending"
    )

    visit search_path(search, show_less_relevant: true)
    expect(page).to have_css("#result_#{result.id}")

    stub_request(:get, result.url).to_return(
      status: 200,
      headers: { "Content-Type" => "text/html; charset=utf-8" },
      body: "<html><body><main><article><h1>Ruby developer role</h1>" \
            "<p>Build Ruby applications and maintain developer tooling for a distributed engineering team.</p>" \
            "<p>Own production services, deployment workflows, monitoring and technical documentation.</p>" \
            "</article></main></body></html>"
    )

    expect do
      Results::VerificationJob.perform_async(result.id, user.id)
    end.to change(Results::VerificationJob.jobs, :size).by(1)

    payload = perform_next_sidekiq_job(Results::VerificationJob, queue: "verifications")

    expect(payload.fetch("rls_user_id")).to eq(user.id)
    expect(result.reload).to have_attributes(
      verification_status: "verified",
      matched_keywords: contain_exactly("ruby", "developer")
    )
    expect(stub_request(:get, result.url)).to have_been_requested.once
  end

  it "updates campaign counters over the live Turbo Stream when verification changes relevance" do
    result = create_system_result(
      search: search,
      target: target,
      title: "Verified result awaiting downgrade",
      relevance_score: 100,
      matched_keywords: %w[ruby developer],
      verification_status: "pending"
    )
    expect(result).to have_attributes(relevance_score: 100, verification_status: "pending")

    # Pending title/URL candidates belong to the less-relevant feed until
    # their page content has been verified.
    visit search_path(search, show_less_relevant: true)
    expect(page).to have_css("turbo-cable-stream-source[connected]")
    expect(page).to have_css("#counter_unread", text: "1")

    result.update!(
      relevance_score: 0,
      matched_keywords: [],
      verification_status: "unverified_error"
    )
    SearchCampaigns::LifecycleNotifier.broadcast_result_update(result)

    within("#result_#{result.id}") do
      expect(page).to have_css("[data-signal-source='search-preview']")
      expect(page).to have_text(/Search preview signals/i)
      expect(page).to have_text(/Fetch failed: error/i)
      expect(page).to have_css("span", text: "ruby", exact_text: true)
      expect(page).to have_css("span", text: "developer", exact_text: true)
    end

    counts = Results::Counters.calculate_filtered(
      search.results,
      {
        status: "unread",
        time_frame: search.time_frame,
        show_acknowledged: search.show_acknowledged,
        show_less_relevant: false
      },
      search
    )
    SearchCampaigns::LifecycleNotifier.broadcast_counters(search, counts)

    expect(page).to have_css("#counter_unread", text: "0")
  end

  it "shows search-preview keyword signals without treating a CAPTCHA result as verified" do
    search.update!(query_conditions: '(ruby OR "ruby on rails") (worldwide OR anywhere)')
    preview = "Ruby On Rails Developer Jobs In Remote jobs. Similar job categories. Front End..."
    result = create_system_result(
      search: search,
      target: target,
      title: "Senior Software Engineer II - Backend/Data - Remote - Indeed.com",
      url: "https://www.indeed.com/viewjob?jk=0e096379cd3f4378",
      content: preview,
      engine: "Degoog/Startpage",
      relevance_score: Results::RelevanceRanker::CAPTCHA_SCORE_FLOOR,
      matched_keywords: [],
      verification_status: "unverified_captcha"
    )

    visit search_path(search, show_less_relevant: true)

    within("#result_#{result.id}") do
      expect(page).to have_css("[data-signal-source='search-preview']")
      expect(page).to have_text(/Search preview signals \(unverified\):/i)
      expect(page).to have_css("span", text: "ruby on rails", exact_text: true)
      expect(page).not_to have_css("span", text: "worldwide", exact_text: true)
      expect(page).not_to have_css("span", text: "anywhere", exact_text: true)
      expect(page).to have_text("CAPTCHA — not verified")
      expect(page).to have_text(preview)
    end

    expect(result.reload).to have_attributes(
      verification_status: "unverified_captcha",
      relevance_score: Results::RelevanceRanker::CAPTCHA_SCORE_FLOOR,
      matched_keywords: []
    )
  end

  it "moves a result to Starred with one click and removes it from Inbox" do
    result = create_system_result(search: search, target: target)
    visit search_path(search)

    within("#result_#{result.id}") do
      click_button "Move to Starred"
    end

    # Wait for the Turbo Stream removal, which is returned only after the
    # status update has committed, before reading through a separate AR object.
    expect(page).to have_no_css("#result_#{result.id}")
    expect(result.reload.status).to eq("interesting")

    visit search_path(search, status: "interesting")
    expect(page).to have_css("#result_#{result.id}")
  end

  it "moves a result to Trash and restores it to Inbox" do
    result = create_system_result(search: search, target: target)
    visit search_path(search)

    within("#result_#{result.id}") do
      click_button "Move to Trash"
    end

    expect(result.reload.status).to eq("garbage")
    expect(page).to have_no_css("#result_#{result.id}")

    visit search_path(search, status: "garbage")
    within("#result_#{result.id}") do
      click_button "Move to Inbox"
    end

    expect(result.reload.status).to eq("unread")
  end

  it "marks a campaign result as Reviewed when its title receives a contextmenu event" do
    result = create_system_result(search: search, target: target, title: "Context-clicked campaign result")
    visit search_path(search)

    expect(page).to have_css("#result_#{result.id}:not(.opacity-50)")
    expect(find("#result_#{result.id}")["data-controller"]).to include("read-status")
    expect(page).to have_css("#result_#{result.id}[data-read-status-ready='true']")
    expect(find("#result_#{result.id} a[data-read-url]")["data-read-url"]).to eq(
      mark_as_read_result_path(result)
    )
    trigger_context_menu("#result_#{result.id} a[data-read-url]")

    expect(page).to have_css(
      "#result_#{result.id}.opacity-50[data-read-status-current-status-value='watched'][data-read-status-saved='true']"
    )
    expect(result.reload.status).to eq("watched")
    expect(result.reload.acknowledged).to be(true)
  end

  it "navigates between Inbox and Reviewed tabs by clicking the tab controls" do
    reviewed = create_system_result(
      search: search,
      target: target,
      title: "Reviewed through tabs",
      status: "watched",
      acknowledged: true
    )

    visit search_path(search)
    expect(page).to have_no_css("#result_#{reviewed.id}")

    within("#search_tabs_navigation") do
      click_link "Reviewed"
    end

    expect(page).to have_current_path(search_path(search, status: "watched"))
    expect(page).to have_css("#result_#{reviewed.id}")

    within("#search_tabs_navigation") do
      click_link "Inbox"
    end
    expect(page).to have_current_path(search_path(search))
    expect(page).to have_no_css("#result_#{reviewed.id}")
  end

  it "changes the result time window by clicking Past Week" do
    recent = create_system_result(search: search, target: target, title: "Recent result")
    old = create_system_result(search: search, target: target, title: "Old result")
    old.update_columns(created_at: 3.months.ago, updated_at: 3.months.ago)

    visit search_path(search)
    expect(page).to have_css("#result_#{recent.id}")
    expect(page).to have_css("#result_#{old.id}")

    click_link "Past Week"

    expect(page).to have_current_path(search_path(search, d: "week"))
    expect(page).to have_css("#result_#{recent.id}")
    expect(page).to have_no_css("#result_#{old.id}")
  end

  it "sorts matching result cards by newest first after clicking Newest" do
    older = create_system_result(search: search, target: target, title: "Older result")
    newer = create_system_result(search: search, target: target, title: "Newer result")
    older.update_columns(created_at: 2.days.ago, updated_at: 2.days.ago)
    newer.update_columns(created_at: 1.hour.ago, updated_at: 1.hour.ago)

    visit search_path(search)
    expect(page).to have_css("#results_pool_list > div#result_#{older.id}")
    expect(page).to have_css("#results_pool_list > div#result_#{newer.id}")

    click_link "Newest"

    expect(page).to have_current_path(search_path(search, sort: "created_desc"))
    expect(page).to have_css("#results_pool_list > div#result_#{newer.id}")
    expect(page).to have_css("#results_pool_list > div#result_#{older.id}")

    card_ids = page.evaluate_script(
      "Array.from(document.querySelectorAll('#results_pool_list > div')).map((el) => el.id)"
    )
    expect(card_ids.index("result_#{newer.id}")).to be < card_ids.index("result_#{older.id}")
  end

  it "filters results by visible text using the search field" do
    ruby_result = create_system_result(
      search: search,
      target: target,
      title: "Ruby Rails Engineer",
      content: "Ruby backend role"
    )
    create_system_result(
      search: search,
      target: target,
      title: "Elixir Phoenix Engineer",
      content: "Elixir backend role"
    )

    visit search_path(search)
    fill_in "Filter matches...", with: "Elixir"
    click_button "Apply"

    expect(page).to have_content("Elixir Phoenix Engineer")
    expect(page).not_to have_content("Ruby Rails Engineer")
    expect(ruby_result.reload.status).to eq("unread")
  end

  it "opens the target-pattern configuration modal from a result card" do
    result = create_system_result(search: search, target: target)
    visit search_path(search)

    within("#result_#{result.id}") do
      click_link "Configure"
    end

    expect(page).to have_css("#modal h3", text: "Configure Link Pattern and Target")
    expect(page).to have_css("[data-controller='path-builder']")

    find_button("Close target configuration").click
    expect(page).to have_no_css("#modal h3", text: "Configure Link Pattern and Target")
  end

  it "preserves filters and already loaded result pages when the target modal is closed" do
    low_result_count = Pagy::DEFAULT[:limit] + 3
    high_result = create_system_result(
      search: search,
      target: target,
      title: "Modal state high relevance result",
      content: "A unique modal state filter marker",
      relevance_score: 100,
      matched_keywords: %w[ruby developer],
      verification_status: "verified"
    )
    low_results = Array.new(low_result_count) do |index|
      create_system_result(
        search: search,
        target: target,
        title: "Modal state below threshold result #{index}",
        content: "A unique modal state filter marker",
        relevance_score: 50,
        matched_keywords: ["ruby"],
        verification_status: "unverified_error",
        created_at: (low_result_count - index).hours.ago
      )
    end
    filters = {
      status: "unread",
      d: "week",
      q: "Modal state",
      sort: "created_asc",
      show_acknowledged: "true"
    }

    visit search_path(search, **filters)

    expect(page).to have_field("Filter matches...", with: "Modal state")
    expect(page).to have_css("#result_#{high_result.id}")
    expect(page).to have_no_css("#result_#{low_results.last.id}")
    expect(page).to have_link("Show results below this threshold")

    click_link "Show results below this threshold"

    expect(page).to have_css("#result_#{low_results.first.id}")
    expect(page).to have_no_css("#result_#{low_results.last.id}")
    # The pagination link is intentionally invisible; IntersectionObserver
    # activates it when it approaches the viewport. Assert its DOM presence.
    expect(page).to have_css(
      "#results_pool_pagination a[data-controller~='infinite-scroll']",
      visible: :all
    )

    page.execute_script(
      "document.querySelector('#results_pool_pagination a[data-controller~=infinite-scroll]')?.click()"
    )

    last_card = find("#result_#{low_results.last.id}")
    loaded_card_ids = page.evaluate_script(
      "Array.from(document.querySelectorAll('#results_pool_list > div')).map((element) => element.id)"
    )
    expect(loaded_card_ids.size).to eq(low_result_count + 1)

    page.execute_script(
      "arguments[0].scrollIntoView({ block: 'center', behavior: 'instant' })",
      last_card.native
    )
    expected_url = page.current_url
    expected_query = Rack::Utils.parse_nested_query(URI.parse(expected_url).query.to_s)
    expect(expected_query).to include(
      "status" => "unread",
      "d" => "week",
      "q" => "Modal state",
      "sort" => "created_asc",
      "show_acknowledged" => "true"
    )

    configure_href = find("#result_#{low_results.last.id} a", text: "Configure")["href"]
    configure_query = Rack::Utils.parse_nested_query(URI.parse(configure_href).query.to_s)
    return_to = configure_query.fetch("redirect_to")
    return_query = Rack::Utils.parse_nested_query(URI.parse(return_to).query.to_s)
    expect(return_query).to include(
      "status" => "unread",
      "d" => "week",
      "q" => "Modal state",
      "sort" => "created_asc",
      "show_acknowledged" => "true",
      "show_less_relevant" => "true"
    )

    within("#result_#{low_results.last.id}") do
      click_link "Configure"
    end

    expect(page).to have_css("#modal h3", text: "Configure Link Pattern and Target")
    expect(page.current_url).to eq(expected_url)
    expected_scroll_y = page.evaluate_script("window.scrollY")
    expect(expected_scroll_y).to be > 0

    find_button("Close target configuration").click

    expect(page).to have_no_css("#modal h3", text: "Configure Link Pattern and Target")
    expect(page.current_url).to eq(expected_url)

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    restored_scroll_y = page.evaluate_script("window.scrollY")

    while (restored_scroll_y - expected_scroll_y).abs > 25 &&
          Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      sleep 0.05
      restored_scroll_y = page.evaluate_script("window.scrollY")
    end

    expect(restored_scroll_y).to be_within(25).of(expected_scroll_y)

    expect(page).to have_field("Filter matches...", with: "Modal state")
    expect(
      page.evaluate_script(
        "Array.from(document.querySelectorAll('#results_pool_list > div')).map((element) => element.id)"
      )
    ).to eq(loaded_card_ids)
    expect(page).to have_css("#result_#{low_results.last.id}")
  end

  it "filters the global Results page by campaign selection" do
    result = create_system_result(search: search, target: target, title: "Campaign Filter Result")
    visit results_path

    check(search.title)

    expect(page).to have_css("#result_#{result.id}")
  end

  it "removes results from other campaigns when the global campaign filter is narrowed" do
    own_result = create_system_result(search: search, target: target, title: "Selected Campaign Result")
    other_search, = create_system_campaign(user: user, title: "Other Results Campaign")
    other_target = other_search.targets.first
    other_result = create_system_result(
      search: other_search,
      target: other_target,
      title: "Unselected Campaign Result"
    )

    visit results_path
    check(search.title)

    expect(page).to have_css("#result_#{own_result.id}")
    expect(page).to have_no_css("#result_#{other_result.id}")
  end

  it "shows acknowledged results only after the user enables Show Acknowledged" do
    result = create_system_result(
      search: search,
      target: target,
      title: "Previously Reviewed Result",
      acknowledged: true
    )
    visit results_path

    expect(page).to have_no_css("#result_#{result.id}")
    check "Show Acknowledged"

    expect(page).to have_css("#result_#{result.id}")
  end

  it "applies a bulk Starred action to all matching results" do
    first = create_system_result(search: search, target: target, title: "Bulk Result One")
    second = create_system_result(search: search, target: target, title: "Bulk Result Two")
    visit search_path(search)

    within("#bulk_actions_top") do
      select "all results", from: "bulk_scope_top"
      accept_confirm do
        click_button "Starred"
      end
    end

    expect(first.reload.status).to eq("interesting")
    expect(second.reload.status).to eq("interesting")
  end
end
