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

    assert_selector "#conversation_#{conversation.id} .Conversation__cue", text: /\AÀ répondre avant \d+ h \d\d\z/
    assert_no_selector "#conversation_#{conversation.id} .Conversation__cue", wait: 12
    assert_selector "#conversation_#{conversation.id} .Conversation__contact .WhatsappLogo"
  end
end
