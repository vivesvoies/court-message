require "test_helper"
require_relative "../support/whatsapp_sends"

# The WhatsApp boxes of the contact form, and what the conversation's header
# says about reaching the person.
class ContactsWhatsappControllerTest < ActionDispatch::IntegrationTest
  include WhatsappSends

  setup do
    @conversation = whatsapp_conversation
    @team = @conversation.team
    @user = create(:user, teams: [ @team ])
    sign_in(@user)
  end

  def update_contact(**whatsapp)
    patch team_contact_url(@team, @contact), params: { contact: { name: @contact.name }, whatsapp: }
  end

  test "« Ne plus écrire à cette personne sur WhatsApp » stops it for every team on the line, and unticking clears it" do
    update_contact(stopped: "1")

    assert @recipient.reload.stopped?
    assert_equal @user, @recipient.stopped_by
    assert ChannelRouting.new(Message.new(conversation: Conversation.find(@conversation.id))).decide.sms?

    other_team = create(:contact, team: create(:team, phone_line: @line), phone: @contact.phone)
    assert WhatsappRecipient.for_contact(other_team, @line).stopped?, "the stop is the person's, on the line"

    update_contact(stopped: "0")
    assert_not @recipient.reload.stopped?
  end

  test "« Accepte de recevoir nos messages sur WhatsApp » records the advisor's tick, for someone who never wrote" do
    contact = create(:contact, team: @team, phone: "+33639980042")

    patch team_contact_url(@team, contact), params: { contact: { name: contact.name }, whatsapp: { desk_opt_in: "1" } }

    recipient = contact.reload.whatsapp_recipient
    assert recipient.desk_opt_in?
    assert_equal @user, recipient.opted_in_by
    assert_equal @line, recipient.phone_line

    patch team_contact_url(@team, contact), params: { contact: { name: contact.name }, whatsapp: { desk_opt_in: "0" } }
    assert_nil recipient.reload.opted_in_at
  end

  test "a malformed WhatsApp field is ignored, not an error" do
    patch team_contact_url(@team, @contact), params: { contact: { name: @contact.name }, whatsapp: "1" }

    assert_response :redirect
    assert_not @recipient.reload.stopped?
  end

  test "a box left unticked creates no WhatsApp person" do
    contact = create(:contact, team: @team, phone: "+33639980042")

    assert_no_difference("WhatsappRecipient.count") do
      patch team_contact_url(@team, contact), params: { contact: { name: contact.name }, whatsapp: { desk_opt_in: "0" } }
    end
  end

  test "the form shows the boxes that apply: the stop for someone who wrote, the tick for someone who did not" do
    get edit_team_contact_url(@team, @contact)
    assert_select "#whatsapp_stopped"
    assert_select "#whatsapp_desk_opt_in", count: 0

    get edit_team_contact_url(@team, create(:contact, :with_conversation, team: @team))
    assert_select "#whatsapp_desk_opt_in"
    assert_select "#whatsapp_stopped", count: 0
  end

  test "no WhatsApp boxes where the line has no WhatsApp" do
    @line.update!(whatsapp_phone_number_id: nil)

    get edit_team_contact_url(@team, @contact)

    assert_select ".ContactForm__whatsapp", count: 0
  end

  test "the conversation's header says what is known about reaching the person" do
    @contact.update!(sms_refused_at: Time.current)
    @recipient.stop!(by: @user)

    get team_conversation_url(@team, @conversation)

    assert_select ".ConversationDetail__notes", text: "Nos SMS n’arrivent pas chez cette personne · WhatsApp arrêté pour cette personne"
  end

  test "the header names the day an advisor recorded the agreement" do
    travel_to Time.zone.local(2026, 11, 30, 10) do
      contact = create(:contact, team: @team, phone: "+33639980042", whatsapp_recipient:
        create(:whatsapp_recipient, phone_line: @line, phone: "+33639980042", opted_in_at: Time.current, opt_in_source: "desk", opted_in_by: @user))

      get team_conversation_url(@team, contact.find_or_create_conversation!)

      assert_select ".ConversationDetail__notes", text: "WhatsApp accepté au guichet le 30 novembre"
    end
  end
end
