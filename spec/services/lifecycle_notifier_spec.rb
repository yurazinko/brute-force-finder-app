# frozen_string_literal: true

require "rails_helper"

RSpec.describe SearchCampaigns::LifecycleNotifier, type: :service do
  let(:user) { create(:user) }
  let(:search) { create(:search, user: user) }
  let!(:result) { create(:result, search: search) }
  let(:counts) { double(unread: 2, interesting: 1, watched: 3, garbage: 0) }

  before do
    allow(ActiveRecord).to receive(:after_all_transactions_commit).and_yield
    allow(SearchCampaigns::CountersRefreshScheduler).to receive(:schedule)
  end

  it "batch-broadcasts newly persisted records after the outer transaction commits" do
    commit_callback = nil
    allow(ActiveRecord).to receive(:after_all_transactions_commit) do |&block|
      commit_callback = block
    end
    allow(Turbo::StreamsChannel).to receive(:broadcast_render_to)

    described_class.broadcast_new_results(search, [result])

    expect(commit_callback).to be_a(Proc)
    expect(Turbo::StreamsChannel).not_to have_received(:broadcast_render_to)

    commit_callback.call

    expect(Turbo::StreamsChannel).to have_received(:broadcast_render_to).with(
      search, :results,
      template: "searches/broadcast_new_results",
      locals: { search: search, new_results: [result] }
    )
  end

  it "replaces an existing result card and refreshes counters after verification commits" do
    expect(SearchCampaigns::CountersRefreshScheduler).to receive(:schedule).with(search)
    expect(Turbo::StreamsChannel).to receive(:broadcast_render_to).with(
      search, :results,
      template: "searches/broadcast_result_update",
      locals: { search: search, result: result }
    )

    described_class.broadcast_result_update(result)
  end

  it "sends all counters in one Turbo Stream render" do
    expect(Turbo::StreamsChannel).to receive(:broadcast_render_to).with(
      search, :results,
      template: "searches/broadcast_counters",
      locals: { counts: counts }
    )

    described_class.broadcast_counters(search, counts)
  end

  it "updates lifecycle chrome without replacing the live tracker message" do
    expect(Turbo::StreamsChannel).to receive(:broadcast_replace_to).with(
      search, :results,
      target: "search_#{search.id}_badge",
      partial: "searches/status_badge",
      locals: { search: search }
    )
    expect(Turbo::StreamsChannel).to receive(:broadcast_update_to).with(
      search, :results,
      target: "search_lifecycle_indicator",
      partial: "searches/status_indicator",
      locals: { search: search }
    )
    expect(Turbo::StreamsChannel).not_to receive(:broadcast_update_to).with(
      search, :results,
      hash_including(target: "search_lifecycle_status")
    )
    expect(Turbo::StreamsChannel).not_to receive(:broadcast_replace_to).with(
      search, :results,
      hash_including(target: "search_lifecycle_status")
    )

    described_class.broadcast_status(search)
  end

  it "broadcasts an optional message separately after status chrome" do
    expect(Turbo::StreamsChannel).to receive(:broadcast_update_to).once.with(
      search, :results,
      target: "search_lifecycle_indicator",
      partial: "searches/status_indicator",
      locals: { search: search }
    ).ordered
    expect(Turbo::StreamsChannel).to receive(:broadcast_render_to).with(
      search, :results,
      template: "searches/update_status",
      locals: { message: "Imported 3 new results" }
    ).ordered

    described_class.broadcast_status(search, "Imported 3 new results")
  end
end
