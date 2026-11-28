require "test_helper"

class AbilityTest < ActiveSupport::TestCase
  setup do
    @user = create(:user)
    @team = @user.teams.first
    @conversation = create(:contact, :with_conversation, team: @team).conversation
  end

  def message_in(conversation)
    Message.new(conversation:, content: "Bonjour")
  end

  test "members use their active teams" do
    ability = Ability.new(@user)

    assert ability.can?(:read, @team)
    assert ability.can?(:create, message_in(@conversation))
    assert ability.can?(:read, @conversation)
  end

  test "members of an archived team can neither open it nor send from it" do
    @team.archive!
    ability = Ability.new(@user)

    assert ability.cannot?(:read, @team)
    assert ability.cannot?(:create, message_in(@conversation))
    assert ability.cannot?(:new, message_in(@conversation))
    assert ability.cannot?(:read, @conversation)
    assert ability.cannot?(:read, @conversation.contact)
  end

  test "archiving one team leaves the member's other teams alone" do
    other = create(:team)
    @user.teams << other
    other_conversation = create(:contact, :with_conversation, team: other).conversation
    @team.archive!
    ability = Ability.new(@user)

    assert ability.can?(:create, message_in(other_conversation))
    assert ability.can?(:read, other)
  end

  test "even site and super admins cannot send from an archived team" do
    @team.archive!

    %i[site_admin super_admin].each do |role|
      admin = create(:user, role:)
      ability = Ability.new(admin)

      assert ability.cannot?(:create, message_in(@conversation)), "#{role} must not send from an archived team"
      assert ability.can?(:manage, @team), "#{role} still administers the team (to unarchive it)"
    end
  end

  test "unarchiving gives the team back" do
    @team.archive!
    @team.unarchive!

    assert Ability.new(@user).can?(:create, message_in(@conversation))
  end

  test "super admins send in any active team, site admins only in their own" do
    other_conversation = create(:contact, :with_conversation, team: create(:team)).conversation

    assert Ability.new(create(:user, role: :super_admin)).can?(:create, message_in(other_conversation))
    assert Ability.new(create(:user, role: :site_admin)).cannot?(:create, message_in(other_conversation))
  end

  test "nobody deletes their own account" do
    User::ROLES.each do |role|
      user = create(:user, role:)

      assert Ability.new(user).cannot?(:destroy, user), role
    end
  end

  test "team admins delete the accounts of their active teams' members only" do
    admin = create(:user, role: :team_admin, teams: [ @team ])
    teammate = create(:user, teams: [ @team ])
    outsider = create(:user)
    ability = Ability.new(admin)

    assert ability.can?(:destroy, teammate)
    assert ability.cannot?(:destroy, outsider)

    @team.archive!
    assert Ability.new(admin).cannot?(:destroy, teammate), "not through an archived team"
  end

  test "site admins delete any account but their own" do
    admin = create(:user, role: :site_admin)

    assert Ability.new(admin).can?(:destroy, create(:user))
  end
end
