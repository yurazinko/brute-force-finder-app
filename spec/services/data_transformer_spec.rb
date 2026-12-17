# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::DataTransformer, type: :model do
  describe ".process" do
    let(:search_id) { 42 }
    let(:user) { User.create!(username: "test@example.com", password: "password") }
    let(:category) { Category.create!(name: "General", user: user) }
    let(:target) { create(:target, domain: "example.com", category: category) }

    let(:search) do
      Search.find_or_create_by!(id: search_id, user: user) do |s|
        s.title = "Ruby Search"
        s.query_conditions = "ruby"
        s.relevance_mode = "balanced"
      end
    end

    let(:prompt) do
      domain_str = target&.domain
      query_prefix = domain_str.present? ? "site:#{domain_str} " : ""
      Prompt.find_or_create_by!(search: search, target: target, full_query_text: "#{query_prefix}#{search.query_conditions}")
    end

    before do
      stub_request(:get, /.*/).to_return(status: 200, body: "<html><body>ruby developer position</body></html>", headers: {})
      allow(Resolv).to receive(:getaddress).and_return("8.8.8.8")
    end

    subject(:processed_records) { described_class.process(search, raw_results, prompt) }

    context "when raw_results is empty or nil" do
      let(:raw_results) { nil }

      it "returns an empty array" do
        expect(processed_records).to eq([])
      end
    end

    context "when results contain invalid or blank URLs" do
      let(:raw_results) do
        [
          { "url" => "", "title" => "Empty" },
          { "url" => "not a valid url", "title" => "Invalid" }
        ]
      end

      it "ignores them and returns an empty array" do
        expect(processed_records).to eq([])
      end
    end

    context "when result domains do not match the target" do
      let(:raw_results) do
        [
          { "url" => "https://wrongdomain.com/page", "title" => "Wrong" }
        ]
      end

      it "filters them out" do
        expect(processed_records).to eq([])
      end
    end

    context "when domains match the target" do
      let(:raw_results) do
        [
          { "url" => "HTTPS://WWW.EXAMPLE.COM/ruby-page-one?utm_source=twitter", "title" => "Ruby Exact Match", "content" => "Ruby Text 1" },
          { "url" => "https://sub.example.com/ruby-page-two", "title" => "Ruby Subdomain Match", "content" => "Ruby Text 2" }
        ]
      end

      it "successfully transforms and normalizes matching records" do
        expect(processed_records.size).to eq(2)
      end

      it "preserves path case while downcasing scheme/domain and stripping www and default queries" do
        first_record = processed_records.find { |r| r[:title] == "Ruby Exact Match" }

        expect(first_record).to include(
          search_id: search_id,
          url: "https://www.example.com/ruby-page-one?utm_source=twitter",
          title: "Ruby Exact Match",
          content: "Ruby Text 1"
        )
        expect(first_record[:url_hash]).to eq(Utils::UrlNormalizer.hash("https://example.com/ruby-page-one"))
        expect(first_record[:created_at]).to be_a(Time)
        expect(first_record[:updated_at]).to be_a(Time)
      end
    end

    context "when deduplicating www and non-www URLs via real UrlNormalizer" do
      let(:raw_results) do
        [
          { "url" => "https://www.example.com/jobs/ruby", "title" => "Job WWW" },
          { "url" => "https://example.com/jobs/ruby", "title" => "Job Plain" }
        ]
      end

      it "generates identical url_hashes for www and non-www variants pointing to the same resource" do
        hashes = processed_records.pluck(:url_hash)
        expect(hashes.size).to eq(2)
        expect(hashes.first).to eq(hashes.last)
      end
    end

    context "when paths differ only by case (case-sensitivity edge case)" do
      let(:raw_results) do
        [
          { "url" => "https://example.com/Jobs/Ruby", "title" => "Upper Path" },
          { "url" => "https://example.com/jobs/ruby", "title" => "Lower Path" }
        ]
      end

      it "treats case-sensitive paths as distinct records with different hashes" do
        urls = processed_records.pluck(:url)
        hashes = processed_records.pluck(:url_hash)

        expect(urls).to include("https://example.com/Jobs/Ruby")
        expect(urls).to include("https://example.com/jobs/ruby")
        expect(hashes.first).not_to eq(hashes.last)
      end
    end

    context "when target is blank" do
      let(:target) { nil }
      let(:raw_results) do
        [
          { "url" => "https://anydomain.com/page", "title" => "Any Ruby page", "content" => "Content" }
        ]
      end

      it "allows any domain without target domain filtering" do
        expect(processed_records.size).to eq(1)
        expect(processed_records.first[:url]).to eq("https://anydomain.com/page")
      end
    end

    context "when target uses a trailing suffix wildcard for nested job pages" do
      let(:target) { create(:target, domain: "remotive.com", category: category) }
      let!(:pattern) do
        TargetPattern.create!(target: target, path_pattern: "/remote/jobs*", is_active: true)
      end
      let(:raw_results) do
        [
          {
            "url" => "https://remotive.com/remote/jobs/software-development/senior-full-stack-software-developer-6923232",
            "title" => "Senior Full Stack Software Developer",
            "content" => "Ruby and Rails position"
          }
        ]
      end

      it "accepts the nested URL and preserves the exact matched pattern for the result card" do
        expect(processed_records.sole).to include(
          target_domain: "remotive.com",
          target_pattern: "/remote/jobs*"
        )
      end
    end

    context "when target domain contains a specific subpath pattern" do
      let!(:pattern) { TargetPattern.create!(target: target, path_pattern: "/blog/*", is_active: true) }
      let(:raw_results) do
        [
          { "url" => "https://example.com/blog/ruby-post", "title" => "Blog Post" },
          { "url" => "https://example.com/shop/item-1", "title" => "Shop Item" }
        ]
      end

      it "only includes URLs matching the path prefix/pattern" do
        expect(processed_records.size).to eq(1)
        expect(processed_records.first[:url]).to eq("https://example.com/blog/ruby-post")
      end
    end

    context "when target domain includes protocol (http/https)" do
      let(:target) { create(:target, domain: "https://example.com", category: category) }

      let(:raw_results) do
        [
          { "url" => "https://example.com/page", "title" => "Ruby Page" }
        ]
      end

      it "correctly strips protocol from target domain and matches URL" do
        expect(processed_records.size).to eq(1)
      end
    end

    context "when result contains malformed URL raising URI::InvalidURIError" do
      let(:raw_results) do
        [
          { "url" => "http://[invalid_host]:8080/path", "title" => "Bad URI" }
        ]
      end

      it "handles URI::InvalidURIError gracefully and ignores the record" do
        expect { processed_records }.not_to raise_error
        expect(processed_records).to eq([])
      end
    end

    context "checking keep_query (allow_query_strings) logic" do
      let(:target) { nil }
      let!(:query_target) { create(:target, domain: "query.com", allow_query_strings: true, category: category) }

      before do
        search.update!(query_conditions: "ruby")
        Prompt.find_or_create_by!(search: search, target: query_target, full_query_text: "site:query.com ruby")
      end

      let(:raw_results) do
        [
          { "url" => "https://example.com/p?q=1", "title" => "Ruby No Query Target Config", "content" => "Unrelated preview" },
          { "url" => "https://query.com/p?q=2", "title" => "Ruby Keep Query Target Config", "content" => "Unrelated preview" }
        ]
      end

      it "preserves query parameters only for allowed domains configured on targets" do
        urls = processed_records.pluck(:url)
        expect(urls).to include("https://example.com/p?q=1")
        expect(urls).to include("https://query.com/p?q=2")
      end
    end

    context "when processing regional subdomains with allow_query_strings enabled" do
      let(:target) { create(:target, domain: "indeed.com", allow_query_strings: true, category: category) }
      let(:raw_results) do
        [
          { "url" => "https://pl.indeed.com/viewjob?jk=c632099926f119ae", "title" => "Ruby Job PL", "content" => "Unrelated preview text" },
          { "url" => "https://ca.indeed.com/viewjob?jk=a111222333b4455c", "title" => "Ruby Job CA", "content" => "Unrelated preview text" }
        ]
      end

      it "matches regional subdomains to the root target domain and keeps query strings" do
        expect(processed_records.size).to eq(2)
      end

      it "generates unique url_hashes for each job on regional subdomains" do
        hashes = processed_records.pluck(:url_hash)
        allow_query = { "indeed.com" => true }
        expect(hashes.first).to eq(Utils::UrlNormalizer.hash("https://pl.indeed.com/viewjob?jk=c632099926f119ae", target_configs: allow_query))
        expect(hashes.last).to eq(Utils::UrlNormalizer.hash("https://ca.indeed.com/viewjob?jk=a111222333b4455c", target_configs: allow_query))
        expect(hashes.first).not_to eq(hashes.last)
      end
    end

    # Покриття сценаріїв Strict та Balanced режимів релевантності
    describe "Relevance Threshold Modes (Strict vs Balanced)" do
      before do
        search.update!(query_conditions: "(ruby) (developer)")
        prompt.update!(full_query_text: "site:#{target.domain} #{search.query_conditions}")
      end

      context "Scenario A: Balanced Mode" do
        before { search.update!(relevance_mode: "balanced") }

        let(:raw_results) do
          [
            { "url" => "https://example.com/partial", "title" => "Ruby only", "content" => "We use ruby language" },
            { "url" => "https://example.com/full", "title" => "Ruby & Developer", "content" => "Ruby developer position" }
          ]
        end

        it "retains primary-only candidates for verification with a zero score and scores full matches at 100" do
          expect(processed_records.size).to eq(2)
          partial = processed_records.find { |record| record[:url].end_with?("/partial") }
          full = processed_records.find { |record| record[:url].end_with?("/full") }

          expect(partial[:relevance_score]).to eq(0)
          expect(partial[:verification_status]).to eq("pending")
          expect(full[:relevance_score]).to eq(100)
          expect(full[:verification_status]).to eq("pending")
        end
      end

      it "retains a preview-only match as a neutral pending candidate for page verification" do
        preview_only_result = {
          "url" => "https://example.com/preview-only",
          "title" => "Search result title",
          "content" => "Ruby developer appears in a noisy search-engine preview"
        }

        records = described_class.process(search, [preview_only_result], prompt)
        expect(records.size).to eq(1)
        record = records.first

        expect(record).to include(
          content: preview_only_result.fetch("content"),
          relevance_score: 0,
          matched_keywords: [],
          verification_status: "pending"
        )
      end

      it "still rejects a result when neither title, URL nor preview has a query signal" do
        unrelated_result = {
          "url" => "https://example.com/unrelated",
          "title" => "General information page",
          "content" => "A page about cooking, travel and home improvement"
        }

        expect(described_class.process(search, [unrelated_result], prompt)).to be_empty
      end

      it "keeps the search preview for display but never uses it to add relevance signals" do
        result_with_title_signal = {
          "url" => "https://example.com/title-match",
          "title" => "Ruby opportunity",
          "content" => "Developer appears only in a recommendation widget in the preview"
        }

        record = described_class.process(search, [result_with_title_signal], prompt).first

        expect(record[:content]).to eq(result_with_title_signal.fetch("content"))
        expect(record[:matched_keywords]).to contain_exactly("ruby")
        expect(record[:relevance_score]).to eq(0)
        expect(record[:verification_status]).to eq("pending")
      end

      context "Scenario B: Strict Mode" do
        before { search.update!(relevance_mode: "strict") }

        let(:raw_results) do
          [
            { "url" => "https://example.com/partial", "title" => "Ruby only", "content" => "We use ruby language" },
            { "url" => "https://example.com/full", "title" => "Ruby & Developer", "content" => "Ruby developer position" }
          ]
        end

        it "retains partial matches for the below-threshold feed and scores full matches at 100" do
          expect(processed_records.size).to eq(2)
          partial = processed_records.find { |record| record[:url].end_with?("/partial") }
          full = processed_records.find { |record| record[:url].end_with?("/full") }

          expect(partial[:relevance_score]).to eq(50)
          expect(partial[:verification_status]).to eq("pending")
          expect(full[:relevance_score]).to eq(100)
          expect(full[:verification_status]).to eq("pending")
        end
      end
    end
  end
end
