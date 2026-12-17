# frozen_string_literal: true

require "rails_helper"

# == Schema Information
#
# Table name: results
#
#  id                    :bigint           not null, primary key
#  acknowledged          :boolean          default(FALSE), not null
#  content               :text
#  engine                :string
#  matched_keywords      :jsonb            not null
#  next_verification_at  :datetime
#  relevance_score       :integer          default(0), not null
#  status                :string           default("unread"), not null
#  target_domain         :string
#  target_pattern        :string
#  title                 :string
#  url                   :string           not null
#  url_hash              :string           not null
#  verification_attempts :integer          default(0), not null
#  verification_status   :string           default("pending"), not null
#  viewed_at             :datetime
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  search_id             :bigint           not null
#  target_id             :bigint
#  user_id               :bigint           not null
#
# Indexes
#
#  idx_results_analytics                           (search_id,status,acknowledged)
#  idx_results_content_trgm                        (content gin_trgm_ops) USING gin
#  idx_results_next_verification_at                (next_verification_at) WHERE (next_verification_at IS NOT NULL)
#  idx_results_title_trgm                          (title gin_trgm_ops) USING gin
#  idx_results_url_trgm                            (url gin_trgm_ops) USING gin
#  index_results_on_created_at                     (created_at)
#  index_results_on_relevance_score                (relevance_score)
#  index_results_on_search_id                      (search_id)
#  index_results_on_search_id_and_relevance_score  (search_id,relevance_score)
#  index_results_on_search_id_and_status           (search_id,status)
#  index_results_on_search_id_and_target_id        (search_id,target_id)
#  index_results_on_search_id_and_url_hash         (search_id,url_hash) UNIQUE
#  index_results_on_search_status_ack_relevance    (search_id,status,acknowledged,relevance_score)
#  index_results_on_target_domain                  (target_domain)
#  index_results_on_target_id                      (target_id)
#  index_results_on_url_hash                       (url_hash)
#  index_results_on_user_id_and_search_id          (user_id,search_id)
#  index_results_on_verification_status            (verification_status)
#
# Foreign Keys
#
#  fk_rails_...  (search_id => searches.id)
#  fk_rails_...  (target_id => targets.id)
#  fk_rails_...  (user_id => users.id)
#
RSpec.describe Result, type: :model do
  let(:user) { User.create!(username: "test@example.com", password: "password") }
  let(:category) { Category.create!(name: "General", user: user) }
  let(:search) do
    Search.create!(title: "Ruby Lead", query_conditions: "ruby", user: user, relevance_mode: "balanced")
  end
  let(:strict_search) do
    Search.create!(title: "Strict Ruby Lead", query_conditions: "ruby", user: user, relevance_mode: "strict")
  end

  let!(:target_rails) { Target.create!(category: category, name: "Ruby on Rails", domain: "rubyonrails.org") }
  let!(:target_github) { Target.create!(category: category, name: "GitHub", domain: "github.com") }
  let!(:target_old) { Target.create!(category: category, name: "Old Domain", domain: "old-domain.com") }

  describe ".top_domains_efficiency" do
    before do
      Result.create!(
        search: search,
        target: target_rails,
        status: "unread",
        relevance_score: 75,
        verification_status: "verified",
        url: "https://rubyonrails.org/1",
        url_hash: "hash_rails_1",
        created_at: 2.days.ago
      )
      Result.create!(
        search: search,
        target: target_rails,
        status: "unread",
        relevance_score: 50,
        verification_status: "verified",
        url: "https://rubyonrails.org/2",
        url_hash: "hash_rails_2",
        created_at: 3.days.ago
      )

      Result.create!(
        search: search,
        target: target_rails,
        status: "unread",
        relevance_score: 0,
        url: "https://rubyonrails.org/zero",
        url_hash: "hash_rails_zero",
        created_at: 1.day.ago
      )

      Result.create!(
        search: strict_search,
        target: target_github,
        status: "garbage",
        relevance_score: 100,
        verification_status: "verified",
        url: "http://github.com/1",
        url_hash: "hash_github_1",
        created_at: 5.days.ago
      )
      Result.create!(
        search: strict_search,
        target: target_github,
        status: "unread",
        relevance_score: 50,
        verification_status: "verified",
        url: "http://github.com/partial",
        url_hash: "hash_github_partial",
        created_at: 4.days.ago
      )

      Result.create!(
        search: search,
        target: target_old,
        status: "unread",
        relevance_score: 10,
        url: "https://old-domain.com/1",
        url_hash: "hash_old_1",
        created_at: 40.days.ago
      )

      Result.create!(
        search: search,
        target: nil,
        status: "unread",
        relevance_score: 15,
        url: "https://orphan-domain.com/1",
        url_hash: "hash_orphan_1",
        created_at: 1.day.ago
      )
    end

    it "aggregates efficiency using each search's threshold and filters out unlinked, partial strict, zero, and old records" do
      stats = described_class.top_domains_efficiency(since: 30.days.ago, limit: 5)

      rails_stat = stats.find { |r| r[:domain] == "rubyonrails.org" }
      github_stat = stats.find { |r| r[:domain] == "github.com" }
      old_stat = stats.find { |r| r[:domain] == "old-domain.com" }
      orphan_stat = stats.find { |r| r[:domain] == "orphan-domain.com" }

      expect(rails_stat[:relevant_results_count]).to eq(2)
      expect(rails_stat[:total_relevance_score]).to eq(125)
      expect(rails_stat[:average_relevance_score]).to eq(62.5)

      expect(github_stat[:relevant_results_count]).to eq(1)
      expect(github_stat[:total_relevance_score]).to eq(100)
      expect(github_stat[:average_relevance_score]).to eq(100.0)

      expect(old_stat).to be_nil
      expect(orphan_stat).to be_nil
    end
  end

  describe ".relevant" do
    it "requires verification and applies the same 75-point strict threshold" do
      verified_threshold = Result.create!(
        search: strict_search, status: "unread", relevance_score: 75,
        verification_status: "verified", url: "https://strict.example/75", url_hash: "strict-75"
      )
      unverified_high_score = Result.create!(
        search: strict_search, status: "unread", relevance_score: 100,
        verification_status: "pending", url: "https://strict.example/pending", url_hash: "strict-pending"
      )
      below_threshold = Result.create!(
        search: strict_search, status: "unread", relevance_score: 74,
        verification_status: "verified", url: "https://strict.example/74", url_hash: "strict-74"
      )

      expect(Result.relevant).to include(verified_threshold)
      expect(Result.relevant).not_to include(unverified_high_score, below_threshold)
    end
  end

  describe "URL hash synchronization (UpdateStatusService)" do
    let(:search2) { Search.create!(title: "Ruby Senior", query_conditions: "senior ruby", user: user) }

    let!(:result1) do
      Result.create!(
        search: search,
        status: "unread",
        acknowledged: false,
        url: "https://example.com/shared-job",
        url_hash: "shared_hash123"
      )
    end

    let!(:result_other_search) do
      Result.create!(
        search: search2,
        status: "unread",
        acknowledged: false,
        url: "https://example.com/shared-job",
        url_hash: "shared_hash123"
      )
    end

    it "propagates acknowledged: true only to records within the specific search scope" do
      success = Results::UpdateStatusService.new(result: result1, status: "watched").call

      expect(success).to be true

      expect(result1.reload.status).to eq("watched")
      expect(result1.acknowledged).to be true

      expect(result_other_search.reload.acknowledged).to be false
      expect(result_other_search.status).to eq("unread")
    end
  end
end
