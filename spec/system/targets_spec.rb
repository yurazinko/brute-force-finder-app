# frozen_string_literal: true

require "rails_helper"
require_relative "../support/capybara_cuprite"
require_relative "../support/system_test_helpers"

RSpec.describe "Targets", type: :system do
  let!(:user) { create_system_user }
  let!(:category) do
    Category.create!(user: user, name: "Target UI Category")
  end
  let!(:target) do
    Target.create!(
      category: category,
      name: "Example Board",
      domain: "example-board.test",
      is_active: true
    )
  end

  before { sign_in_through_ui(user) }

  def choose_new_path_rule(index, mode)
    choose_path_rule(
      trigger: "path-part-trigger-#{index}",
      menu: "path-part-menu-#{index}",
      option: "path-part-mode-#{index}-#{mode}",
      title: path_rule_title(mode)
    )
  end

  def enter_new_path_part(index, value)
    menu_selector = "[data-testid='path-part-menu-#{index}']"
    unless page.has_css?(menu_selector, visible: true)
      page.find("[data-testid='path-part-trigger-#{index}']", visible: true).click
    end

    expect(page).to have_css(menu_selector, visible: true)
    page.find("[data-testid='path-part-input-#{index}']", visible: true).set(value)
    page.find("[data-testid='path-part-apply-#{index}']", visible: true).click
    expect(page).not_to have_css(menu_selector, visible: true)
  end

  def choose_edit_path_rule(index, mode)
    choose_path_rule(
      trigger: "edit-path-part-trigger-#{index}",
      menu: "edit-path-part-menu-#{index}",
      option: "edit-path-part-mode-#{index}-#{mode}",
      title: path_rule_title(mode)
    )
  end

  def choose_path_rule(trigger:, menu:, option:, title:)
    menu_selector = "[data-testid='#{menu}']"
    trigger_element = page.find("[data-testid='#{trigger}']", visible: true)
    trigger_element.click
    expect(page).to have_css("[data-testid='#{trigger}'][aria-expanded='true']", visible: true)
    expect(page).to have_css(menu_selector, visible: true)
    expect(page).to have_css("#{menu_selector} [data-testid='#{option}']", text: title, visible: true)
    page.find("#{menu_selector} [data-testid='#{option}']", visible: true).click
    expect(page).not_to have_css(menu_selector, visible: true)
  end

  def path_rule_title(mode)
    {
      "exact" => "Only this exact name",
      "folder_wildcard" => "Any single page here (*)",
      "prefix_wildcard" => "A name beginning with this text",
      "deep_wildcard" => "Everything below (**)",
      "suffix_wildcard" => "Starts with this and anything deeper (*)"
    }.fetch(mode)
  end

  it "opens the unified React target editor from a category" do
    visit category_path(category)
    click_link "Add New Target"

    expect(page).to have_css("[data-controller='path-builder'][data-path-builder-mode-value='target']")
    expect(page).to have_css("[data-path-builder-target-category-id-value='#{category.id}']")
  end

  it "opens the editor for an existing target" do
    visit category_path(category)
    within("#target_#{target.id}") do
      click_link "Edit"
    end

    expect(page).to have_css("[data-controller='path-builder'][data-path-builder-mode-value='target']")
    expect(page).to have_css("[data-path-builder-target-id-value='#{target.id}']")
    expect(page).to have_css("[data-path-builder-target-name-value='Example Board']")
  end

  it "matches this page and deeper pages when the last address part is chosen" do
    visit category_path(category)
    within("#target_#{target.id}") do
      click_link "Edit"
    end

    click_button "Add URL rule"
    enter_new_path_part(0, "remote")

    page.find("button[title='Add another part after /']").click
    enter_new_path_part(1, "jobs")
    choose_new_path_rule(1, "suffix_wildcard")

    expect(page).to have_content(
      "The address must start with \"/remote/jobs\". It may end there or continue into deeper pages."
    )
    click_button "Save URL rule"
    expect(page).to have_content("/remote/jobs*")
    expect(target.target_patterns.exists?(path_pattern: "/remote/jobs*")).to be(true)
  end

  it "saves and reopens a rule that includes anything further down" do
    visit category_path(category)
    within("#target_#{target.id}") do
      click_link "Edit"
    end

    click_button "Add URL rule"
    choose_new_path_rule(0, "deep_wildcard")

    expect(page).to have_content(
      "Starting at the home page, this matches the page itself and everything below it, " \
      "no matter how many pages deep."
    )
    click_button "Save URL rule"
    expect(page).to have_content("/**")

    pattern = target.target_patterns.find_by!(path_pattern: "/**")
    expect(Results::UrlMatcher.matches?("https://#{target.domain}/jobs/nested/role", target.reload)).to be(true)

    click_button "Edit"
    expect(page).to have_field("Edit URL rule /**", with: "/**")
    choose_edit_path_rule(0, "deep_wildcard")
    expect(page).to have_css(
      "[data-testid='edit-path-part-trigger-0']",
      text: "Everything below (**)",
      visible: true
    )
    click_button "Save"
    expect(page).to have_content("/**")

    expect(pattern.reload.path_pattern).to eq("/**")
  end

  it "keeps two separate one-level choices as two address parts" do
    visit category_path(category)
    within("#target_#{target.id}") do
      click_link "Edit"
    end

    click_button "Add URL rule"
    choose_new_path_rule(0, "folder_wildcard")
    page.find("button[title='Add another part after /']").click
    choose_new_path_rule(1, "folder_wildcard")

    click_button "Save URL rule"
    expect(page).to have_content("/*/*")
    expect(target.target_patterns.exists?(path_pattern: "/*/*")).to be(true)
  end

  it "toggles a target from Active to Disabled" do
    visit category_path(category)
    within("#target_#{target.id}") do
      click_button "Active"
    end

    # Turbo submits this PATCH asynchronously. Wait for the updated category
    # row before reading the record, so the assertion observes the committed
    # request rather than racing the browser's fetch.
    within("#target_#{target.id}") do
      expect(page).to have_button("Disabled")
    end
    expect(target.reload.is_active).to be(false)
    visit category_path(category)
    within("#target_#{target.id}") do
      expect(page).to have_button("Disabled")
    end
  end

  it "deletes a target from the category list" do
    visit category_path(category)
    within("#target_#{target.id}") do
      accept_confirm { click_button "Delete" }
    end

    expect(page).to have_content("No target sites have been added to this category yet.")
    expect(Target.uncached { Target.exists?(target.id) }).to be(false)
  end
end
