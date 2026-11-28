require "test_helper"

class TeamsControllerTest < ActionDispatch::IntegrationTest
  include QueryCounting

  def with_normal_user
    @teams = create_list(:team, 3)
    @user = create(:user, teams: @teams)
    @team = @user.teams.first
    sign_in @user
  end

  def with_team_admin
    @user = create(:user, role: :team_admin)
    @team = @user.teams.first
    sign_in @user
  end

  def with_site_admin
    @user = create(:user, role: :site_admin)
    @team = @user.teams.first
    sign_in @user
  end

  ### Normal users

  test "should get show" do
    with_normal_user
    get team_url(@team)

    assert_response :success
  end

  test "should show picker on index" do
    with_normal_user
    get teams_url

    assert_response :success
  end

  test "should not show edit buttons on picker" do
    with_normal_user
    get teams_url

    assert_select "[href=\"#{edit_team_path(@team)}\"]", count: 0
  end

  test "should redirect normal users to their team if team.count is 1" do
    user = create(:user)

    assert_equal(1, user.teams.count)

    sign_in user
    get teams_url

    assert_redirected_to(team_conversations_url(user.teams.first))
  end

  test "should show picker when param is set" do
    user = create(:user)
    assert_equal(1, user.teams.count)

    sign_in user
    get teams_url(picker: "show")

    assert_response :success
  end

  test "should show a message to teamless users" do
    user = create(:user, teams: [])
    assert_equal(0, user.teams.count)

    sign_in user
    get teams_url
    assert_select "p", text: I18n.t("teams.index.no_team")
  end

  test "should explain that a team is archived on any of its pages" do
    with_normal_user
    @team.archive!

    [ team_url(@team), team_conversations_url(@team), team_contacts_url(@team) ].each do |url|
      get url

      assert_response :forbidden, url
      assert_select "h2", text: I18n.t("errors.archived_team.title")
    end
  end

  test "should explain it to site admins too" do
    with_site_admin
    @team.archive!

    get team_url(@team)

    assert_response :forbidden
    assert_select "h2", text: I18n.t("errors.archived_team.title")
  end

  test "should leave archived teams out of the picker" do
    with_normal_user
    archived = @teams.last
    archived.archive!

    get teams_url(picker: "show")

    assert_response :success
    assert_no_match archived.name, response.body
    assert_match @teams.first.name, response.body
  end

  test "should send users whose only remaining team is active straight to it" do
    with_normal_user
    @teams.drop(1).each(&:archive!)

    get teams_url

    assert_redirected_to team_conversations_url(@teams.first)
  end

  test "should tell users whose teams are all archived" do
    with_normal_user
    @teams.each(&:archive!)

    get teams_url

    assert_response :forbidden
    assert_select "h2", text: I18n.t("errors.archived_team.title")
  end

  test "should show users on GET /team/:id" do
    with_normal_user
    get team_url(@team)

    assert_response :success
    assert_select "header", text: I18n.t("teams.show.title")
  end

  test "should NotFound on GET /team/:id with wrong team" do
    with_normal_user
    assert_raises(ActiveRecord::RecordNotFound) {
      get team_url("this-team-does-not-exist")
    }
  end

  test "should not get edit" do
    with_normal_user
    get edit_team_url(@team)
    assert_response :forbidden
  end

  test "should not update team" do
    with_normal_user
    patch team_url(@team), params: { team: {} }
    assert_response :forbidden
  end

  test "should get menu for user" do
    with_normal_user
    get menu_team_url(@team)

    assert_redirected_to team_conversations_url(@team)
  end

  ### Admins

  test "should get index even with only one team" do
    with_team_admin
    assert_equal(1, @user.teams.count)

    get teams_url
    assert_response :success
  end

  test "should show edit buttons on picker" do
    with_team_admin
    get teams_url
    assert_select "[href=\"#{edit_team_path(@team)}\"]", count: 1
  end

  test "should display new team button to admins" do
    skip "feature currently in discussion"
    with_team_admin
    get teams_url
    assert_select "[href=\"#{new_team_path}\"]", count: 1
  end

  test "should show every team to site admins" do
    skip "feature removed, could be readded"
    with_site_admin
    other_teams = create_list(:team, 3)

    get teams_url

    assert_select "[href=\"#{team_path(other_teams.first)}\"]", count: 1
    assert_select "[href=\"#{team_path(other_teams.second)}\"]", count: 1
    assert_select "[href=\"#{team_path(other_teams.last)}\"]", count: 1
  end

  test "should not how every team to team admins" do
    user = create(:user, role: :team_admin)
    other_teams = create_list(:team, 3)
    sign_in user

    get teams_url

    assert_select "[href=\"#{team_path(other_teams.first)}\"]", count: 0
    assert_select "[href=\"#{team_path(other_teams.second)}\"]", count: 0
    assert_select "[href=\"#{team_path(other_teams.last)}\"]", count: 0
  end

  test "should get edit" do
    with_team_admin
    get edit_team_url(@team)
    assert_response :success
  end

  test "should update team" do
    with_team_admin
    patch team_url(@team), params: { team: {} }
    assert_redirected_to team_url(@team)
    assert_equal I18n.t("teams.update.success"), flash[:notice]
  end

  test "should load the team page in as many queries for 6 members as for 2" do
    with_normal_user
    create(:user, teams: [ @team ])
    with_two = queries_for_get(team_url(@team))
    create_list(:user, 4, teams: [ @team ])

    assert_equal with_two, queries_for_get(team_url(@team))
  end

  test "should load the team picker in as many queries for 6 teams as for 3" do
    with_normal_user
    with_three = queries_for_get(teams_url(picker: "show"))
    @user.teams << create_list(:team, 3)

    assert_equal with_three, queries_for_get(teams_url(picker: "show"))
  end
end
