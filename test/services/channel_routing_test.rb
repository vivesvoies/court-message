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

  test "inside the window we answer on WhatsApp, whatever the person's channel" do
    conversation = whatsapp_conversation(wrote: 1.hour.ago)
    @contact.update!(preferred_channel: "sms")

    assert decide(conversation).whatsapp?, "we answer where they wrote"
  end

  test "outside the window free text goes by SMS, even for a person whose channel is WhatsApp" do
    conversation = whatsapp_conversation(wrote: 2.days.ago)
    @contact.update!(preferred_channel: "whatsapp")

    assert decide(conversation).sms?
  end

  test "starts on WhatsApp for a person whose channel, or whose team's default, is WhatsApp" do
    conversation = whatsapp_conversation(wrote: nil)
    routing = -> { ChannelRouting.new(Message.new(conversation: Conversation.find(conversation.id))) }
    assert_not routing.call.starts_on_whatsapp?, "teams start on SMS unless said otherwise"

    @contact.team.update!(default_channel: "whatsapp")
    assert routing.call.starts_on_whatsapp?

    @contact.update!(preferred_channel: "sms")
    assert_not routing.call.starts_on_whatsapp?, "the person's channel wins over the team's"

    @contact.update!(preferred_channel: "whatsapp")
    @contact.team.update!(default_channel: "sms")
    assert routing.call.starts_on_whatsapp?
  end

  test "never starts on WhatsApp where WhatsApp found no account on the number, or the line has none" do
    conversation = whatsapp_conversation(wrote: nil)
    @contact.update!(preferred_channel: "whatsapp")
    routing = -> { ChannelRouting.new(Message.new(conversation: Conversation.find(conversation.id))) }

    @recipient.update!(unreachable_at: Time.current)
    assert_not routing.call.starts_on_whatsapp?

    @recipient.update!(unreachable_at: nil)
    @line.update!(whatsapp_paused_at: Time.current)
    assert_not routing.call.starts_on_whatsapp?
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
