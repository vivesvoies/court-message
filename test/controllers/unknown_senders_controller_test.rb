require "test_helper"

class UnknownSendersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user)
    @team = @user.teams.first
    @known = create(:contact, :with_conversation, team: @team, name: "Mme Martin")
    @unknown = create(:contact, :with_conversation, team: @team, name: nil, origin: :inbound, phone: "+33639980002")
    sign_in @user
  end

  test "lists unknown senders on their own tab only" do
    get team_conversations_url(@team, show: "unknown")
    assert_response :success
    assert_select "#conversations .Conversation", count: 1
    assert_select "#conversations", text: /06 39 98 00 02/

    get team_conversations_url(@team, show: "all")
    assert_select "#conversations .Conversation", count: 1
    assert_select "#conversations", text: /Mme Martin/
  end

  test "shows the count of unknown senders on the third tab" do
    get team_conversations_url(@team)

    assert_select "#unknown_senders_count_#{@team.id}:not([hidden])", text: "1"
  end

  test "opens an unknown sender's conversation with the unknown senders' list" do
    get team_conversation_url(@team, @unknown.conversation)

    assert_select "[role=tab][aria-selected=true][title='Expéditeurs inconnus']"
    assert_select ".ConversationDetail__footer .ConversationDetail__unknown-actions" do
      assert_select "a", text: "Créer le contact"
      assert_select "button", text: "Ignorer ce numéro"
    end
  end

  test "blocks a number from its conversation" do
    post block_team_contact_url(@team, @unknown)

    assert_redirected_to team_conversations_url(@team, show: "unknown")
    assert @unknown.reload.blocked?
    assert_equal @user, @unknown.blocked_by
  end

  test "keeps unknown and blocked numbers out of the directory" do
    @known.block!(by: @user)
    named = create(:contact, team: @team, name: "M. Durand")

    get team_contacts_url(@team)

    assert_includes response.body, named.name
    assert_not_includes response.body, "06 39 98 00 02"
    assert_not_includes response.body, "Mme Martin"
  end

  test "lets team admins unblock numbers from the team page" do
    @user.update!(role: :team_admin)
    @unknown.block!(by: @user)

    get team_url(@team)
    assert_select ".TeamShow__blocked li", text: /06 39 98 00 02/

    delete unblock_team_contact_url(@team, @unknown)
    assert_redirected_to team_url(@team)
    assert_not @unknown.reload.blocked?
  end

  test "keeps unblocking for team admins" do
    @unknown.block!(by: @user)

    get team_url(@team)
    assert_select ".TeamShow__blocked", count: 0

    delete unblock_team_contact_url(@team, @unknown)
    assert @unknown.reload.blocked?
  end

  test "creating a contact for a number waiting as an unknown sender names it" do
    conversation = @unknown.conversation

    assert_no_difference([ "Contact.count", "Conversation.count" ]) do
      post team_contacts_url(@team), params: { contact: { name: "M. Durand", phone: "06 39 98 00 02" }, create_conversation: true }
    end

    assert_redirected_to team_contact_url(@team, @unknown)
    assert_equal "M. Durand", @unknown.reload.name
    assert_not @unknown.unidentified?
    assert_equal conversation, @unknown.conversation, "its conversation and messages stay"
  end

  test "keeps the number an unknown sender wrote from" do
    get edit_team_contact_url(@team, @unknown)
    assert_select "input[name='contact[phone]'][readonly]"

    patch team_contact_url(@team, @unknown), params: { contact: { name: "M. Durand", phone: "+33639980009" } }

    assert_equal [ "M. Durand", "+33639980002" ], [ @unknown.reload.name, @unknown.phone ]
  end

  test "focuses the name of an unknown sender's contact" do
    get edit_team_contact_url(@team, @unknown)

    assert_select "input[name='contact[name]'][autofocus]"
    assert_select ".ContactEdit__unknown-hint"
    assert_select "button", text: "Supprimer le contact", count: 0
  end
end
