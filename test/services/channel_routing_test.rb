require "test_helper"
require_relative "../support/whatsapp_sends"

class ChannelRoutingTest < ActiveSupport::TestCase
  include WhatsappSends

  def decide(conversation, **options)
    ChannelRouting.new(Message.new(conversation: Conversation.find(conversation.id), content: "Bonjour"), **options).decide
  end

  test "WhatsApp, free, while the person's last WhatsApp message is less than 24 hours old" do
    route = decide(whatsapp_conversation(wrote: 23.hours.ago))

    assert route.whatsapp?
    assert_equal "text", route.kind
    assert_equal @line, route.phone_line
    assert_not route.pinned
  end

  test "SMS once the window has closed, or for someone who never wrote" do
    conversation = whatsapp_conversation(wrote: 25.hours.ago)
    assert decide(conversation).sms?

    @recipient.update!(last_inbound_at: nil)
    assert decide(conversation).sms?
  end

  test "SMS for a person we were asked to stop writing to on WhatsApp, until they write again" do
    conversation = whatsapp_conversation(wrote: 1.hour.ago)
    @recipient.stop!(by: create(:user))
    assert decide(conversation).sms?

    @recipient.update!(last_inbound_at: 1.minute.from_now)
    assert decide(conversation).whatsapp?, "they wrote after the stop: replies are allowed"
  end

  test "SMS when the line has no WhatsApp, or Meta switched it off" do
    conversation = whatsapp_conversation
    @line.update!(whatsapp_paused_at: Time.current)
    assert decide(conversation).sms?

    @line.update!(whatsapp_paused_at: nil, whatsapp_phone_number_id: nil)
    assert decide(conversation).sms?
  end

  test "a person who wrote to another line is not reached from this one" do
    conversation = whatsapp_conversation
    @recipient.update!(phone_line: create(:phone_line, whatsapp_phone_number_id: "other"))

    assert decide(conversation).sms?
  end

  test "finds the person by the contact's number when the contact was not linked" do
    conversation = whatsapp_conversation
    @contact.update_columns(whatsapp_recipient_id: nil)

    assert decide(conversation).whatsapp?
  end

  test "nothing for a person our SMS don't reach outside the window, unless the agent sends it anyway" do
    conversation = whatsapp_conversation(wrote: nil, sms_refused: true)

    route = decide(conversation)
    assert route.blocked?
    assert_equal :sms_refused, route.reason

    anyway = decide(conversation, sms_anyway: true)
    assert anyway.sms?
    assert anyway.pinned, "an SMS the agent chose stays an SMS"
  end

  test "WhatsApp still reaches a person our SMS don't reach, inside the window" do
    assert decide(whatsapp_conversation(sms_refused: true)).whatsapp?
  end

  test "a pinned channel stays" do
    conversation = whatsapp_conversation
    message = Message.new(conversation:, content: "Bonjour", channel: :sms, channel_pinned: true)

    assert ChannelRouting.new(message).decide.sms?
  end
end
