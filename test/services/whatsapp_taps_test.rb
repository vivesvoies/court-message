require "test_helper"
require_relative "../support/whatsapp_sends"

# A tap on a reminder's button arrives as the person's message, linked to
# the reminder it answers by WhatsApp's context.id, and nothing answers it.
class WhatsappTapsTest < ActiveSupport::TestCase
  include WhatsappSends

  setup do
    @conversation = reminder_conversation
    @reminder = reminder_message(@conversation)
    @client = FakeClient.new
    WhatsappProvider.new(client: @client).submit(@reminder)
    @wamid = @reminder.attempts.sole.provider_message_id
    @conversation.mark_as_read!
  end

  def tap_message = Message.inbound_status.order(:id).last

  test "« Je confirme » on a template: the person's message, linked to its reminder, with the button's id, unread, nothing sent" do
    receive_whatsapp(:message_button, context_id: @wamid, from: "33639980041", bsuid: @recipient.bsuid)

    tap = tap_message
    assert_equal "Je confirme", tap.content
    assert_equal @reminder, tap.in_reply_to
    assert_equal "confirm", tap.provider_info["button_id"]
    assert_equal @conversation.id, tap.conversation_id
    assert @conversation.reload.unread?
    assert_equal 1, @client.calls.size, "nothing sent back"
    assert_equal 1, Message.where.not(status: "inbound").count
  end

  test "« Je ne pourrai pas » on a free message inside the window: its reply id" do
    receive_whatsapp(:message_interactive, context_id: @wamid, from: "33639980041", bsuid: @recipient.bsuid)

    assert_equal @reminder, tap_message.in_reply_to
    assert_equal "decline", tap_message.provider_info["button_id"]
  end

  test "a tap on a reminder SMS took over still finds it, by the WhatsApp attempt's id" do
    WhatsappFallback.take_over!(@reminder.reload, attempt: @reminder.attempts.sole, reason: :expired)
    assert_nil @reminder.reload.provider_message_id

    receive_whatsapp(:message_button, context_id: @wamid, from: "33639980041", bsuid: @recipient.bsuid)

    assert_equal @reminder, tap_message.in_reply_to
  end

  test "a context.id from another conversation, or unknown, links to nothing" do
    other = create(:outbound_message, provider_message_id: "wamid.elsewhere")

    receive_whatsapp(:message_button, context_id: "wamid.elsewhere", from: "33639980041", bsuid: @recipient.bsuid)
    assert_nil tap_message.in_reply_to
    assert_not_equal other.conversation_id, tap_message.conversation_id

    receive_whatsapp(:message_button, context_id: "wamid.unknown", from: "33639980041", bsuid: @recipient.bsuid)
    assert_nil tap_message.in_reply_to
    assert_equal "Je confirme", tap_message.content
  end

  test "the thread shows the reminder above the tap" do
    receive_whatsapp(:message_button, context_id: @wamid, from: "33639980041", bsuid: @recipient.bsuid)

    html = ApplicationController.render(partial: "messages/message", locals: { message: tap_message })
    assert_includes html, "En réponse à :"
    assert_includes html, "Pimms Médiation Nîmes : vous avez rendez-vous"
  end
end
