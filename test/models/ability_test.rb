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
end
