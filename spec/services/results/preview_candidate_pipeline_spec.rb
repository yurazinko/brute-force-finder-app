# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Preview candidate promotion pipeline", type: :service do
  let(:user) { create(:user) }
  let(:category) { create(:category, user: user) }
  let(:target) { create(:target, category: category, domain: "example.com") }
  let(:search) do
    create(
      :search,
      user: user,
      title: "Ruby developer campaign",
      query_conditions: "ruby developer",
      relevance_mode: "balanced"
    )
  end
  let(:prompt) do
    create(
      :prompt,
      search: search,
      target: target,
      full_query_text: "site:example.com ruby developer",
      status: "active"
    )
  end
  let(:preview_only_result) do
    {
      url: "https://example.com/careers/marketing-assistant",
      title: "Marketing Assistant",
      content: "Ruby developer jobs mentioned in a similar roles sidebar and footer",
      engine: "SearXNG"
    }
  end

  before do
    allow(SearchCampaigns::LifecycleNotifier).to receive(:broadcast_new_results)
    allow(SearchCampaigns::CountersRefreshScheduler).to receive(:schedule)
    allow(Results::VerificationJob).to receive(:enqueue_after_commit)
  end

  it "persists preview-only hits as neutral pending records and queues real page verification" do
    response = nil
    expect do
      response = SearchCampaigns::ResultHandler.call(prompt, data: [preview_only_result])
    end.to change(search.results, :count).by(1)

    candidate = search.results.find_by!(url: preview_only_result.fetch(:url))
    expect(candidate).to have_attributes(
      relevance_score: 0,
      matched_keywords: [],
      verification_status: "pending"
    )
    expect(candidate.content).to eq(preview_only_result.fetch(:content))
    expect(response).to include(raw_count: 1, new_count: 1)
    expect(Results::VerificationJob).to have_received(:enqueue_after_commit).with([candidate.id], user.id)
  end
end
