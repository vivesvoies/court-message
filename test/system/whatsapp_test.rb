require "application_system_test_case"

class WhatsappTest < ApplicationSystemTestCase
  setup do
    @team = create(:team)
    @user = create(:user, teams: [ @team ])
    sign_in @user
    resize_to_desktop
  end

  # Rendered when the message came, the cue must not outlive the window on
  # a page left open.
  test "the list stops saying until when to answer once the WhatsApp window closes" do
    contact = create(:contact, team: @team, name: "Samira Haddad", whatsapp_recipient: create(:whatsapp_recipient))
    conversation = contact.find_or_create_conversation!
    create(:inbound_message, sender: contact, conversation:, channel: :whatsapp, content: "Bonjour",
      provider_info: { "timestamp" => (WhatsappRecipient::WINDOW.ago + 8.seconds).iso8601 })

    visit team_conversations_url(@team)

    assert_selector "#conversation_#{conversation.id} .Conversation__cue", text: /\AFenêtre de discussion ouverte jusqu’à (aujourd’hui|demain) à \d+ h( \d\d)?\z/
    assert_no_selector "#conversation_#{conversation.id} .Conversation__cue", wait: 12
    assert_selector "#conversation_#{conversation.id} .Conversation__contact .WhatsappLogo"
  end

  # The composer says « WhatsApp » while the person's window is open; on a
  # page left open, it says « SMS » as soon as the window closes, which is
  # where the next message will go.
  test "the composer switches from WhatsApp to SMS when the window closes" do
    line = create(:phone_line, whatsapp_phone_number_id: "1065")
    @team.update!(phone_line: line)
    recipient = create(:whatsapp_recipient, phone_line: line, phone: "+33639980041", last_inbound_at: WhatsappRecipient::WINDOW.ago + 8.seconds)
    contact = create(:contact, team: @team, name: "Samira Haddad", phone: "+33639980041", whatsapp_recipient: recipient)
    conversation = contact.find_or_create_conversation!

    visit team_conversation_url(@team, conversation)

    assert_selector ".MessageForm__channel[data-state=whatsapp]", text: "WhatsApp"
    assert_selector "label.MessageForm__attach-btn"
    fill_in "message[content]", with: "Bonjour Madame Haddad, votre rendez-vous est confirmé pour demain à 10 heures. " * 3
    assert_selector ".MessageForm__channel[data-state=sms]", text: "SMS · 2 SMS", wait: 12
    # Photos and PDF only on WhatsApp: the button says so, greyed out.
    assert_no_selector "label.MessageForm__attach-btn"
    assert_selector "button.MessageForm__attach-btn[disabled]"
  end

  # « Canal privilégié » changes in one click on the contact's page, without
  # opening the form, and the page says it is saved.
  test "an agent chooses the person's channel in one click" do
    line = create(:phone_line, whatsapp_phone_number_id: "1065")
    @team.update!(phone_line: line, default_channel: "whatsapp")
    contact = create(:contact, team: @team, name: "Samira Haddad", phone: "+33639980041")
    contact.find_or_create_conversation!

    visit team_contact_url(@team, contact)

    assert_selector ".ChannelChoice__option[aria-pressed=true]", text: "Par défaut (WhatsApp)"
    assert_text "Choisissez WhatsApp avec l’accord de la personne."
    click_on "SMS"

    assert_selector ".ChannelChoice__option[aria-pressed=true]", text: "SMS"
    assert_selector ".ChannelChoice__saved", text: "Enregistré"
    assert_equal "sms", contact.reload.preferred_channel
  end
end
