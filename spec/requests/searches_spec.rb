# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Searches", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:user) { create(:user) }
  let(:category) { Category.create!(name: "Platforms") }
  let!(:target1) { Target.create!(category: category, name: "Lever", domain: "lever.co") }
  let!(:target2) { Target.create!(category: category, name: "Greenhouse", domain: "greenhouse.io") }

  let!(:search) do
    Search.create!(
      user: user,
      title: "Ruby Backend",
      query_conditions: "ruby",
      time_frame: "week",
      status: "pending",
      targets: [target1, target2]
    )
  end

  before do
    sign_in user if respond_to?(:sign_in)

    mock_counts = Results::Counters::Counts.new(unread: 1, watched: 0, interesting: 0, garbage: 0)
    allow(Results::Counters).to receive(:calculate_filtered).and_return(mock_counts)

    allow_any_instance_of(Results::Query).to receive(:call).and_return(Result.none)
  end

  describe "GET /searches (index)" do
    it "returns a successful response and lists searches" do
      get searches_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ruby Backend")
    end
  end

  describe "GET /searches/:id (show)" do
    context "without filters (HTML)" do
      it "returns a successful response and shows search details and live stream targets" do
        get search_path(search)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Ruby Backend")
        assert_select "#live_tracker_message"
        assert_select "#search_lifecycle_indicator"
        assert_select "#search_success_status", count: 0
        assert_select "#results_pool_list"
      end
    end

    context "with Turbo Stream format" do
      it "returns a successful response for dynamic updates" do
        get search_path(search, format: :turbo_stream)
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      end
    end

    context "with filters applied" do
      it "successfully filters by status and time frame parameters" do
        mock_result = search.results.create!(
          title: "Senior Dev",
          url: "https://lever.co/1",
          url_hash: "abc123hash",
          status: "interesting"
        )

        allow_any_instance_of(Results::Query).to receive(:call).and_return([mock_result])

        get search_path(search), params: { status: "interesting", d: "day" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Senior Dev")
      end
    end
  end

  describe "GET /searches/new (new)" do
    context "without clone_from parameter" do
      it "returns a successful response and renders empty search form" do
        get new_search_path

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Ruby Backend (Copy)")
      end

      it "offers the Balanced and Strict relevance rules" do
        get new_search_path

        assert_select 'select[name="search[relevance_mode]"] option[value="balanced"]', text: /Balanced/
        assert_select 'select[name="search[relevance_mode]"] option[value="strict"]', text: /Strict/
      end
    end

    context "with a quick_search_token parameter" do
      let(:token) { SecureRandom.hex(16) }

      before do
        allow(QuickSearch::Store).to receive(:fetch).with(token).and_return(
          "query" => 'Ruby "on Rails" remote jobs'
        )
      end

      it "prefills the campaign title and query from the quick search" do
        get new_search_path(quick_search_token: token)

        expect(response).to have_http_status(:ok)
        title_input = css_select('input[name="search[title]"]').first
        expect(title_input["value"]).to eq('Search for Ruby "on Rails" remote jobs')
        expect(response.body).to include(root_path(quick_search: token))
        assert_select "input[name='quick_search_token'][value='#{token}']"
        builder = css_select("[data-react-portal-initial-value-value]").first
        expect(builder["data-react-portal-initial-value-value"])
          .to eq('"Ruby" "on Rails" "remote" "jobs"')
      end
    end

    context "with valid clone_from parameter" do
      it "pre-fills form inputs with donor attributes, including the relevance rule" do
        search.update!(relevance_mode: "balanced")

        get new_search_path(clone_from: search.id)

        expect(response).to have_http_status(:ok)

        expect(response.body).to include("Ruby Backend (Copy)")
        expect(response.body).to include("ruby")
        assert_select 'select[name="search[relevance_mode]"] option[value="balanced"][selected]'
      end
    end

    context "with non-existent clone_from parameter" do
      it "fallbacks to an empty search form" do
        get new_search_path(clone_from: 0)

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Ruby Backend (Copy)")
      end
    end
  end

  describe "GET /searches/:id/edit (edit)" do
    it "returns a successful response" do
      get edit_search_path(search)
      expect(response).to have_http_status(:ok)
    end
  end

  describe "POST /searches (create)" do
    context "with valid parameters" do
      let(:valid_params) do
        {
          search: {
            title: "Elixir Developer",
            query_conditions: "elixir OR phoenix",
            time_frame: "month",
            relevance_mode: "balanced",
            status: "pending",
            target_ids: [target1.id, target2.id]
          }
        }
      end

      it "creates a new Search and redirects to its show page" do
        expect do
          post searches_path, params: valid_params
        end.to change(Search, :count).by(1)

        created_search = Search.last
        expect(created_search.time_frame).to eq("month")
        expect(created_search.relevance_mode).to eq("balanced")
        expect(response).to redirect_to(search_path(created_search))

        follow_redirect!
        expect(response.body).to include("Search criteria was successfully created.")
      end
    end

    context "when created from Quick Search" do
      let(:quick_token) { SecureRandom.hex(16) }
      let(:quick_search_data) do
        {
          "token" => quick_token,
          "user_id" => nil,
          "query" => "Ruby on Rails",
          "status" => "completed"
        }
      end
      let(:quick_search_results) do
        [
          {
            "url" => "https://example.com/rails-job",
            "url_hash" => "quick-result-hash",
            "title" => "Ruby Rails developer",
            "content" => "Unrelated footer and sidebar preview text",
            "engine" => "SearXNG",
            "status" => "watched",
            "acknowledged" => true,
            "relevance_score" => 95,
            "matched_keywords" => %w[Ruby Rails],
            "verification_status" => "verified",
            "created_at" => 2.hours.ago.iso8601
          }
        ]
      end

      before do
        allow(QuickSearch::Store).to receive(:fetch).with(quick_token).and_return(quick_search_data)
        allow(QuickSearch::Store).to receive(:results).with(quick_token).and_return(quick_search_results)
        get new_search_path(quick_search_token: quick_token)
      end

      it "copies transient results and preserves their read status in the saved campaign" do
        expect do
          post searches_path,
               params: {
                 quick_search_token: quick_token,
                 search: {
                   title: "Search for Ruby on Rails",
                   query_conditions: '"Ruby" "on" "Rails"',
                   relevance_mode: "balanced"
                 }
               }
        end.to change(Result, :count).by(1)

        created_search = user.searches.order(:id).last
        imported_result = created_search.results.find_by!(url_hash: "quick-result-hash")

        expect(imported_result.status).to eq("watched")
        expect(imported_result.acknowledged).to be(true)
        expect(imported_result.relevance_score).to eq(95)
        expect(imported_result.matched_keywords).to eq(%w[Ruby Rails])
        expect(imported_result.verification_status).to eq("pending")
        expect(response).to redirect_to(search_path(created_search))

        follow_redirect!
        expect(response.body).to include("1 Quick Search result transferred.")
      end
    end

    context "with invalid parameters" do
      let(:invalid_params) do
        {
          search: {
            title: "",
            query_conditions: "",
            time_frame: "invalid_frame"
          }
        }
      end

      it "does not create a search and returns unprocessable content" do
        expect do
          post searches_path, params: invalid_params
        end.not_to change(Search, :count)

        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  describe "PATCH /searches/:id (update)" do
    context "with Turbo Stream format" do
      context "with valid parameters" do
        it "updates the search and responds with proper stream updates" do
          patch search_path(search, format: :turbo_stream),
                params: { search: { title: "Updated Title", relevance_mode: "balanced" } }

          expect(response).to have_http_status(:ok)
          expect(search.reload.title).to eq("Updated Title")
          expect(search.relevance_mode).to eq("balanced")

          assert_select "turbo-stream[action='replace'][target='flash-container']"
        end
      end

      context "with invalid parameters" do
        it "does not update and replaces the flash container with an error alert" do
          allow_any_instance_of(Search).to receive(:update).and_return(false)

          patch search_path(search, format: :turbo_stream), params: { search: { title: "" } }

          expect(response).to have_http_status(:ok)
          assert_select "turbo-stream[action='replace'][target='flash-container']"
        end
      end
    end

    context "with HTML format" do
      context "when updating from the search show page" do
        it "updates and redirects to the search show page with flash notice" do
          patch search_path(search), params: { search: { title: "HTML Update" } }
          expect(response).to redirect_to(search_path(search))

          follow_redirect!
          expect(response.body).to include("Search criteria was successfully updated.")
        end
      end

      context "when an explicit return path is supplied" do
        it "updates and redirects back to that path" do
          patch search_path(search),
                params: { return_to: searches_path, search: { title: "Index Update" } }

          expect(response).to redirect_to(searches_path)

          follow_redirect!
          expect(response.body).to include("Search criteria was successfully updated.")
        end
      end

      context "when the return path points outside the application" do
        it "falls back to the search page instead of redirecting externally" do
          patch search_path(search),
                params: { return_to: "https://example.evil/", search: { title: "Safe Redirect" } }

          expect(response).to redirect_to(search_path(search))
        end
      end

      context "with invalid attributes" do
        it "returns unprocessable content and renders edit form" do
          allow_any_instance_of(Search).to receive(:update).and_return(false)

          patch search_path(search), params: { search: { title: "" } }
          expect(response).to have_http_status(:unprocessable_content)
        end
      end
    end
  end

  describe "POST /searches/:id/activate (activate)" do
    context "with Turbo Stream format" do
      context "when activation succeeds" do
        before do
          allow_any_instance_of(Search).to receive(:activate_search!).and_return(true)
        end

        it "updates lifecycle chrome without replacing the live tracker message" do
          post activate_search_path(search, format: :turbo_stream), params: { target_ids: [target1.id] }

          expect(response).to have_http_status(:ok)
          expect(response.media_type).to eq("text/vnd.turbo-stream.html")
          assert_select "turbo-stream[action='replace'][target='search_#{search.id}_badge']"
          assert_select "turbo-stream[action='update'][target='search_lifecycle_indicator']"
          assert_select "turbo-stream[target='search_lifecycle_status']", count: 0
          assert_select "turbo-stream[target='live_tracker_message']", count: 0
          assert_select "turbo-stream[target='search_success_status']", count: 0
        end
      end

      context "when activation fails" do
        before do
          allow_any_instance_of(Search).to receive(:activate_search!).and_return(false)
        end

        it "replaces the flash container with an error alert via turbo stream" do
          post activate_search_path(search, format: :turbo_stream), params: { target_ids: [target1.id] }

          expect(response).to have_http_status(:ok)
          assert_select "turbo-stream[action='replace'][target='flash-container']"
        end
      end
    end

    context "with Standard HTML format" do
      context "when activation succeeds" do
        before do
          allow_any_instance_of(Search).to receive(:activate_search!).and_return(true)
        end

        it "initializes the pipeline and redirects with a success notice" do
          post activate_search_path(search), params: { target_ids: [target1.id, target2.id] }
          expect(response).to redirect_to(search_path(search))

          follow_redirect!
          expect(response.body).to include("Scraping pipeline successfully initialized!")
        end
      end

      context "when activation fails" do
        before do
          allow_any_instance_of(Search).to receive(:activate_search!).and_return(false)
        end

        it "redirects to show page with an alert message" do
          post activate_search_path(search), params: { target_ids: [target1.id] }
          expect(response).to redirect_to(search_path(search))

          follow_redirect!
          expect(response.body).to include("Failed to activate search. Check system logs.")
        end
      end
    end
  end

  describe "POST /searches/:id/toggle_pause (toggle_pause)" do
    context "with HTML format" do
      it "toggles state and redirects with flash notice" do
        allow_any_instance_of(Search).to receive(:paused?).and_return(false)
        expect_any_instance_of(Search).to receive(:pause!)

        patch toggle_pause_search_path(search)

        expect(response).to redirect_to(search_path(search))
      end
    end

    context "with Turbo Stream format" do
      it "returns a successful turbo stream response" do
        allow_any_instance_of(Search).to receive(:paused?).and_return(true)
        expect_any_instance_of(Search).to receive(:resume!)

        patch toggle_pause_search_path(search, format: :turbo_stream)

        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      end
    end
  end

  describe "POST /searches/:id/complete (complete)" do
    before do
      allow_any_instance_of(Search).to receive(:force_complete!).and_return(true)
    end

    context "with HTML format" do
      it "forces completion and redirects with flash notice" do
        patch complete_search_path(search)

        expect(response).to redirect_to(search_path(search))
        follow_redirect!
        expect(response.body).to include("Campaign completed.")
      end
    end

    context "with Turbo Stream format" do
      it "returns a successful turbo stream response" do
        patch complete_search_path(search, format: :turbo_stream)

        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      end
    end
  end

  describe "DELETE /searches/:id (destroy)" do
    it "destroys the search and redirects to index" do
      expect do
        delete search_path(search)
      end.to change(Search, :count).by(-1)

      expect(response).to redirect_to(searches_path)

      follow_redirect!
      expect(response.body).to include("Search and all its results were successfully deleted.")
    end
  end
end
