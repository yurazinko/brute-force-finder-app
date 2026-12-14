# frozen_string_literal: true

require "rails_helper"

RSpec.describe Results::ResultFilter, type: :service do
  let(:user) { User.create!(username: "test@example.com", password: "password") }
  let(:category) { Category.create!(name: "General", user: user) }
  let(:target) { create(:target, domain: "example.com", category: category) }
  let(:search) { create(:search, user: user, relevance_mode: "balanced") }
  let(:prompt) { instance_double("Prompt", target: target, full_query_text: 'site:example.com (ruby OR "ruby on rails")') }
  let(:target_configs) { { "example.com" => true } }

  let(:valid_result) do
    {
      "url" => "https://example.com/jobs/dev?jk=c632099926f119ae&src=search",
      "title" => "Senior Developer",
      "content" => "We are looking for an experienced software engineer."
    }
  end

  let(:rank_result) do
    instance_double(
      Results::RelevanceRanker::RankResult,
      relevance_score: 100,
      matched_keywords: %w[ruby developer],
      verification_status: "verified",
      valid?: true,
      primary_group_missing: false
    )
  end

  subject { described_class.new(valid_result, prompt, search) }

  describe "constructor compatibility" do
    it "accepts the legacy two-argument call and derives Search from a real prompt when available" do
      real_prompt = create(:prompt, search: search, target: target, full_query_text: "site:example.com ruby")
      ruby_result = valid_result.merge("title" => "Ruby software engineer", "content" => "Unrelated preview text")
      filter = described_class.new(ruby_result, real_prompt)

      expect(filter).to be_a(described_class)
      expect(filter.valid?).to be(true)
    end
  end

  describe "#valid?" do
    context "when URL is blank" do
      let(:valid_result) { { "url" => "", "title" => "Test", "content" => "Test" } }

      it "returns false without delegating to RelevanceRanker" do
        expect(Results::RelevanceRanker).not_to receive(:call)
        expect(subject.valid?).to be false
      end
    end

    context "when URL does not match the target domain" do
      let(:valid_result) { { "url" => "https://other-domain.com/job", "title" => "Ruby", "content" => "Ruby" } }

      it "returns false without delegating to RelevanceRanker" do
        expect(Results::RelevanceRanker).not_to receive(:call)
        expect(subject.valid?).to be false
      end
    end

    context "when URL and domain match target" do
      before do
        allow(Results::DorkParser).to receive(:parse).with(prompt.full_query_text).and_return(
          Results::DorkParser::Query.new(groups: [%w[ruby]])
        )
      end

      it "uses only title and URL signals to retain a pending candidate for full-page verification" do
        expected_candidate_text = "Senior Developer /jobs/dev"

        expect(Results::RelevanceRanker).to receive(:call)
          .with(valid_result, expected_candidate_text, [%w[ruby]], valid_result["url"],
                excluded_terms: [], strict_mode: false)
          .and_return(rank_result)

        expect(subject.valid?).to be true
        expect(subject.rank_result).to have_attributes(
          relevance_score: 100,
          matched_keywords: %w[ruby developer],
          verification_status: "pending",
          valid?: true
        )
      end

      it "uses preview matches only as a hint to queue real page verification" do
        preview_only = valid_result.merge(
          "title" => "Generic search result",
          "content" => "Ruby developer text copied from an unrelated footer and sidebar"
        )
        filter = described_class.new(preview_only, prompt, search)

        expect(Results::RelevanceRanker).to receive(:call).with(
          preview_only,
          "Generic search result /jobs/dev",
          [%w[ruby]],
          preview_only.fetch("url"),
          excluded_terms: [], strict_mode: false
        ).and_call_original

        expect(filter.valid?).to be(true)
        expect(filter.candidate_source).to eq(:preview)
        expect(filter.rank_result).to have_attributes(
          relevance_score: 0,
          matched_keywords: [],
          verification_status: "pending",
          valid?: true
        )
      end

      it "does not retain a candidate when the preview does not contain any query keyword" do
        unrelated_preview = valid_result.merge(
          "title" => "Generic search result",
          "content" => "A general article about cooking and travel"
        )
        filter = described_class.new(unrelated_preview, prompt, search)

        expect(filter.valid?).to be(false)
        expect(filter.candidate_source).to be_nil
        expect(filter.rank_result.matched_keywords).to be_empty
      end

      it "uses a partial preview match only to enqueue verification without exposing matched terms" do
        allow(Results::DorkParser).to receive(:parse).with(prompt.full_query_text).and_return(
          Results::DorkParser::Query.new(groups: [%w[ruby], %w[developer], %w[remote]])
        )
        preview_only = valid_result.merge(
          "title" => "Generic result",
          "content" => "Developer mention in a search result preview"
        )
        filter = described_class.new(preview_only, prompt, search)

        expect(filter.valid?).to be(true)
        expect(filter.candidate_source).to eq(:preview)
        expect(filter.rank_result.matched_keywords).to be_empty
        expect(filter.rank_result.relevance_score).to eq(0)
        expect(filter.rank_result.verification_status).to eq("pending")
      end

      it "uses title and URL signals only and keeps candidates pending until page verification" do
        title_and_url_match = valid_result.merge(
          "title" => "Ruby developer",
          "content" => "Completely unrelated search-engine preview"
        )
        filter = described_class.new(title_and_url_match, prompt, search)

        expect(filter.valid?).to be(true)
        expect(filter.rank_result.matched_keywords).to contain_exactly("ruby")
        expect(filter.rank_result.verification_status).to eq("pending")
      end

      context "when RelevanceRanker considers result invalid" do
        let(:rank_result) do
          instance_double(
            Results::RelevanceRanker::RankResult,
            relevance_score: 0,
            matched_keywords: [],
            verification_status: "pending",
            valid?: false,
            primary_group_missing: true
          )
        end

        it "returns false" do
          allow(Results::RelevanceRanker).to receive(:call).and_return(rank_result)
          expect(subject.valid?).to be false
        end
      end
    end

    context "when URL is on a regional subdomain with query parameters" do
      let(:indeed_target) { create(:target, domain: "indeed.com", category: category) }
      let(:indeed_prompt) { instance_double("Prompt", target: indeed_target, full_query_text: "site:indeed.com ruby") }
      let(:target_configs) { { "indeed.com" => true } }

      let(:valid_result) do
        {
          "url" => "https://pl.indeed.com/viewjob?jk=c632099926f119ae",
          "title" => "Ruby Developer PL",
          "content" => "Job description in Poland"
        }
      end

      subject { described_class.new(valid_result, indeed_prompt, search) }

      before do
        allow(Results::DorkParser).to receive(:parse).with(indeed_prompt.full_query_text).and_return(
          Results::DorkParser::Query.new(groups: [%w[ruby]])
        )
      end

      it "successfully validates regional subdomain URLs with parameters" do
        allow(Results::RelevanceRanker).to receive(:call).and_return(rank_result)
        expect(subject.valid?).to be true
      end
    end
  end

  describe "extracted component dependencies" do
    describe "Results::DorkParser" do
      it "treats comma-separated standalone terms as separate ordered groups" do
        expect(Results::DorkParser.parse_groups("ruby, developer")).to eq([["ruby"], ["developer"]])
      end

      it "correctly parses boolean groups and standalone words" do
        query = 'site:apply.workable.com tld:io (ruby OR "ruby on rails") /date (krakow OR cracow) developer'
        groups = Results::DorkParser.parse_groups(query)

        expect(groups).to contain_exactly(
          ["ruby", "ruby on rails"],
          %w[krakow cracow],
          ["developer"]
        )
      end

      it "groups top-level OR alternatives and preserves quoted phrases as one keyword" do
        expect(Results::DorkParser.parse_groups('"мостиська" OR "городок"'))
          .to eq([%w[мостиська городок]])
        expect(Results::DorkParser.parse_groups("мостиська OR городок"))
          .to eq([%w[мостиська городок]])

        expect(Results::DorkParser.parse_groups('"ruby on rails" developer'))
          .to eq([["ruby on rails"], ["developer"]])
        expect(Results::DorkParser.parse_groups("ruby developer"))
          .to eq([["ruby"], ["developer"]])
      end

      it "ignores supported search operators while extracting keyword groups" do
        query = 'site:example.com intitle:ruby inurl:careers (rails OR "ruby on rails")'

        expect(Results::DorkParser.parse_groups(query)).to eq([["rails", "ruby on rails"]])
      end

      it "handles lowercased operators like or/and/not without treating them as keywords" do
        query = "(react or vue) and senior"
        groups = Results::DorkParser.parse_groups(query)

        expect(groups).to contain_exactly(
          %w[react vue],
          ["senior"]
        )
      end

      it "preserves keyword-group order around parenthesized alternatives" do
        query = 'first (ruby OR "ruby on rails") last'

        expect(Results::DorkParser.parse_groups(query)).to eq([
                                                                ["first"],
                                                                ["ruby", "ruby on rails"],
                                                                ["last"]
                                                              ])
      end
    end

    describe "Results::UrlMatcher with query parameters and subdomains" do
      let(:path_target) { create(:target, domain: "indeed.com", category: category) }

      before do
        TargetPattern.create!(target: path_target, path_pattern: "/viewjob", is_active: true)
      end

      it "matches URLs with query parameters against target path" do
        url = "https://www.indeed.com/viewjob?jk=c632099926f119ae&from=serp"
        expect(Results::UrlMatcher.matches?(url, path_target)).to be true
      end

      it "matches regional subdomains with query parameters against target domain and path" do
        url = "https://pl.indeed.com/viewjob?jk=c632099926f119ae"
        expect(Results::UrlMatcher.matches?(url, path_target)).to be true
      end

      it "returns false for invalid query parameters or non-matching paths on subdomains" do
        url = "https://pl.indeed.com/account/login?next=/viewjob"
        expect(Results::UrlMatcher.matches?(url, path_target)).to be false
      end

      it "handles malformed or complex query parameters without throwing errors" do
        url = "https://pl.indeed.com/viewjob?jk=123&tags[]=ruby&tags[]=rails#section"
        expect { Results::UrlMatcher.matches?(url, path_target) }.not_to raise_error
        expect(Results::UrlMatcher.matches?(url, path_target)).to be true
      end
    end
  end
end
