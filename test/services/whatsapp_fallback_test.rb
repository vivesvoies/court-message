require "test_helper"
require_relative "../support/whatsapp_sends"

class WhatsappFallbackTest < ActiveSupport::TestCase
  include WhatsappSends

  # A WhatsApp message Meta accepted, as WhatsappProvider leaves it.
  def accepted_message(conversation)
    message = agent_message(conversation)
    WhatsappProvider.new(client: FakeClient.new(WhatsappSends.answer(:accepted, wamid: "wamid.ours"))).submit(message)
    [ message.reload, message.attempts.sole ]
  end

  test "on a gateway line, one statement switches the message to SMS and hands it to the Pi" do
    conversation = whatsapp_conversation(line: whatsapp_line(provider: "sms_gateway", sms_gateway: create(:sms_gateway)))
    message, attempt = accepted_message(conversation)

    assert_equal :sms, WhatsappFallback.take_over!(message, attempt:, reason: :test)

    message.reload
    assert message.sms_channel?
    assert message.channel_pinned?
    assert message.unsent_status?
    assert_nil message.provider_message_id
    assert message.outbound_uuid, "the uuid is what the Pi claims"
    assert_equal [ message ], @line.sms_gateway.claim_messages!.to_a
  end

  test "a message with a file is never switched to SMS: « Message non distribué », « Réessayer »" do
    conversation = whatsapp_conversation(line: whatsapp_line(provider: "sms_gateway", sms_gateway: create(:sms_gateway)))
    message, attempt = accepted_message(conversation)
    message.update_columns(media_status: "attached")

    assert_equal :undelivered, WhatsappFallback.take_over!(message, attempt:, reason: :test)

    message.reload
    assert message.whatsapp_channel?
    assert message.failed_status?
    assert_nil message.outbound_uuid
    assert_empty @line.sms_gateway.claim_messages!.to_a, "nothing for the Pi"
  end

  test "the SMS takes the team's SMS route: the fallback line when the WhatsApp line's gateway is down" do
    fallback = create(:phone_line)
    conversation = whatsapp_conversation(line: whatsapp_line(provider: "sms_gateway", sms_gateway: create(:sms_gateway), fallback_phone_line: fallback))
    message, attempt = accepted_message(conversation)

    WhatsappFallback.take_over!(message, attempt:, reason: :test)

    message.reload
    assert_equal fallback, message.phone_line
    assert message.submitted_status?, "sent through the fallback line's provider"
  end

  test "on a gateway line there is no second step to crash in" do
    conversation = whatsapp_conversation(line: whatsapp_line(provider: "sms_gateway", sms_gateway: create(:sms_gateway)))
    message, attempt = accepted_message(conversation)

    OutboundMessagesService.stub(:new, ->(*) { flunk "a second step" }) do
      WhatsappFallback.take_over!(message, attempt:, reason: :test)
    end

    assert message.reload.outbound_uuid
  end

  test "a send no attempt carried (a wall said no) is taken over once" do
    message = agent_message(whatsapp_conversation)

    assert_equal :sms, WhatsappFallback.take_over!(message, attempt: nil, reason: :walled)
    assert_nil WhatsappFallback.take_over!(Message.find(message.id), attempt: nil, reason: :walled), "now an SMS: never again"
  end

  test "on a line without a gateway, the SMS goes through its provider after the commit" do
    message, attempt = accepted_message(whatsapp_conversation)

    WhatsappFallback.take_over!(message, attempt:, reason: :test)

    message.reload
    assert message.sms_channel?
    assert message.submitted_status?, "handed to the SMS provider"
    assert message.outbound_uuid
  end

  test "takes over once: a second failure, a replayed event or a second click find nothing" do
    message, attempt = accepted_message(whatsapp_conversation)

    assert_equal :sms, WhatsappFallback.take_over!(message, attempt:, reason: :failed)
    assert_nil WhatsappFallback.take_over!(Message.find(message.id), attempt:, reason: :failed)
    assert_nil WhatsappFallback.take_over!(message, attempt:, reason: :agent)
  end

  test "failed twice by Meta: one SMS" do
    message, = accepted_message(whatsapp_conversation)

    2.times { receive_whatsapp(:status_failed, wamid: "wamid.ours", code: 131000) }

    assert message.reload.sms_channel?
    assert_equal 1, Message.where(conversation: message.conversation).count
  end

  test "never takes over a message resting in failed, which « Réessayer » may send" do
    message, attempt = accepted_message(whatsapp_conversation)
    message.update_columns(status: "failed")

    assert_nil WhatsappFallback.take_over!(message, attempt:, reason: :test)
    assert message.reload.whatsapp_channel?
  end

  test "an agent's switch from failed matches failed only: a « Réessayer » that moved it on wins" do
    message = agent_message(whatsapp_conversation)
    WhatsappProvider.new(client: FakeClient.new(meta_refuses(131056))).submit(message)
    attempt = message.attempts.sole
    Message.where(id: message.id).update_all(status: "unsent") # « Réessayer » got there first

    assert_nil WhatsappFallback.take_over!(message, attempt:, reason: :agent, statuses: %w[failed])
    assert message.reload.whatsapp_channel?
  end

  test "never takes over for an older attempt than the message's current one" do
    message, attempt = accepted_message(whatsapp_conversation)
    message.update_columns(provider_message_id: "wamid.newer")

    assert_nil WhatsappFallback.take_over!(message, attempt:, reason: :test)
  end

  test "a delivery racing the take-over: delivered first, nothing is switched" do
    message, attempt = accepted_message(whatsapp_conversation)
    receive_whatsapp(:status, wamid: "wamid.ours", status: "delivered")

    assert_nil WhatsappFallback.take_over!(message, attempt:, reason: :agent)
    assert message.reload.delivered_status?
  end

  test "a delivery after the take-over lands on the WhatsApp attempt, and the bubble says it arrived there too" do
    message, attempt = accepted_message(whatsapp_conversation)
    WhatsappFallback.take_over!(message, attempt:, reason: :agent)
    sms_status = message.reload.status

    receive_whatsapp(:status, wamid: "wamid.ours", status: "delivered")

    assert_equal "delivered", attempt.reload.status
    message.reload
    assert_equal sms_status, message.status, "the SMS's own status is the network's"
    assert message.provider_info["whatsapp_arrived_at"]
  end

  test "for a person our SMS don't reach: « Message non distribué », and the conversation unread" do
    conversation = whatsapp_conversation
    message, attempt = accepted_message(conversation)
    @contact.update_columns(sms_refused_at: Time.current)
    conversation.update!(read: true)

    assert_equal :undelivered, WhatsappFallback.take_over!(Message.find(message.id), attempt:, reason: :failed)

    message.reload
    assert message.undeliverable_status?
    assert message.whatsapp_channel?
    assert_nil message.outbound_uuid
    assert_not conversation.reload.read
  end
end
