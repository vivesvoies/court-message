require "test_helper"
require_relative "../support/whatsapp_sends"

# The line under the message box: what will happen to the agent's message.
class ComposerChannelTest < ActionDispatch::IntegrationTest
  include WhatsappSends
  include ActiveJob::TestHelper
  include Turbo::Broadcastable::TestHelper

  setup do
    @conversation = whatsapp_conversation
    sign_in(create(:user, teams: [ @conversation.team ]))
  end

  def composer
    get new_message_url(conversation_id: @conversation.id)
    assert_response :success
  end

  test "« WhatsApp » while the window is open, switching to SMS when it closes" do
    composer

    assert_select ".MessageForm__channel[data-state=whatsapp]", text: /WhatsApp/ do
      assert_select "svg.WhatsappLogo"
      assert_select "[data-switch-at]"
      assert_select "template", text: /SMS/
    end
    assert_select "button[name=sms_anyway][hidden]"
  end

  test "« SMS » once the window has closed" do
    @recipient.update!(last_inbound_at: 2.days.ago)

    composer

    assert_select ".MessageForm__channel[data-state=sms]", text: "SMS"
    assert_select "[data-message-box-target=segments]"
  end

  test "says why nothing can go, and offers « Envoyer quand même » instead of the send button" do
    @recipient.update!(last_inbound_at: 2.days.ago)
    @contact.update!(sms_refused_at: Time.current)

    composer

    assert_select ".MessageForm__channel[data-state=blocked]",
      text: "Envoi impossible : nos SMS n’arrivent pas, et WhatsApp n’est pas disponible pour cette personne. Vous pouvez l’envoyer quand même par SMS."
    assert_select "button[name=sms_anyway]:not([hidden])", text: "Envoyer quand même"
    assert_select "button[data-message-box-target=send][hidden]"
  end

  test "open pages hear when the person writes on WhatsApp: the line is rendered again" do
    @recipient.update!(last_inbound_at: 2.days.ago)

    streams = capture_turbo_stream_broadcasts(@conversation) do
      perform_enqueued_jobs { receive_whatsapp(:message_text, from: "33639980041", bsuid: @recipient.bsuid) }
    end

    line = streams.find { |stream| stream["target"] == "composer_channel_conversation_#{@conversation.id}" }
    assert line, "no broadcast of the composer's line"
    assert_includes line.to_html, 'data-state="whatsapp"'
  end
end
