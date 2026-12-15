# frozen_string_literal: true

require "rails_helper"
require "sidekiq/testing"
require_relative "../support/capybara_cuprite"
require_relative "../support/system_test_helpers"
require_relative "../support/search_engine_http_helpers"

RSpec.describe "Campaign prompt processing", type: :system do
  let!(:user) { create_system_user }

  before do
    Sidekiq::Testing.fake!
    Prompts::ProcessorJob.jobs.clear
    Results::VerificationJob.jobs.clear
    sign_in_through_ui(user)
  end

  after do
    Prompts::ProcessorJob.jobs.clear
    Results::VerificationJob.jobs.clear
  end

  it "runs the activated prompt through the real collectors and persists its result" do
    search, _category, target = create_system_campaign(
      user: user,
      title: "End-to-end Ruby Discovery"
    )
    result_url = "https://#{target.domain}/careers/ruby-developer"

    with_stubbed_search_engine_apis(result_url: result_url) do
      visit search_path(search)
      click_button "🚀 Run Discovery Now"

      expect(page).to have_content("Scraping pipeline successfully initialized!")
      expect(search.reload.status).to eq("processing")
      expect(Prompts::ProcessorJob.jobs.size).to eq(1)

      prompt_payload = perform_next_sidekiq_job(Prompts::ProcessorJob, queue: "scraping")
      prompt = search.prompts.find_by!(target: target)
      result = search.results.find_by!(url: result_url)

      expect(prompt_payload.fetch("rls_user_id")).to eq(user.id)
      expect(prompt.reload.status).to eq("success")
      expect(search.reload.status).to eq("completed")
      expect(result).to have_attributes(
        title: "Ruby developer role",
        verification_status: "pending"
      )
      expect(Results::VerificationJob.jobs.map { |job| job.fetch("args") })
        .to contain_exactly([result.id, user.id])
    end
  end
end
