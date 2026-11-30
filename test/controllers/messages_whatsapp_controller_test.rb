require "test_helper"
require_relative "../support/whatsapp_sends"

# An agent's message, routed between WhatsApp and SMS, and what « Réessayer »
# and « Envoyer par SMS » do with a WhatsApp message.
class MessagesWhatsappControllerTest < ActionDispatch::IntegrationTest
  include WhatsappSends

  setup do
    @conversation = whatsapp_conversation
    @user = create(:user, teams: [ @conversation.team ])
    sign_in(@user)
  end

  def send_message(content = "Bonjour", client: FakeClient.new, **params)
    WhatsappClient.stub(:new, client) do
      post messages_url, params: { message: { conversation_id: @conversation.id, content: }, **params }, as: :turbo_stream
    end
    Message.where(conversation: @conversation).order(:id).last
  end

  test "goes on WhatsApp while the person's window is open" do
    client = FakeClient.new
    message = send_message(client:)

    assert_response :success
    assert message.whatsapp_channel?
    assert message.submitted_status?
    assert_equal @line, message.phone_line
    assert_equal 1, client.calls.size
  end

  test "goes by SMS once the window has closed" do
    @recipient.update!(last_inbound_at: 2.days.ago)
    client = FakeClient.new

    message = send_message(client:)

    assert message.sms_channel?
    assert_empty client.calls
  end

  test "sends nothing to a person our SMS don't reach, and keeps the agent's words" do
    @recipient.update!(last_inbound_at: 2.days.ago)
    @contact.update!(sms_refused_at: Time.current)

    assert_no_difference("Message.count") { send_message }

    assert_response :unprocessable_entity
    assert_match "Envoi impossible", flash[:notice]
  end

  test "« Envoyer quand même » sends it by SMS, pinned" do
    @recipient.update!(last_inbound_at: 2.days.ago)
    @contact.update!(sms_refused_at: Time.current)

    message = send_message(sms_anyway: "1")

    assert message.sms_channel?
    assert message.channel_pinned?
  end

  test "« Réessayer » on a WhatsApp message routes it again: by SMS once the window has closed" do
    message = send_message(client: FakeClient.new(meta_refuses(131056)))
    assert message.reload.failed_status?
    @recipient.update!(last_inbound_at: 2.days.ago)

    post retry_message_url(message), as: :turbo_stream

    assert_response :success
    message.reload
    assert message.sms_channel?
    assert message.submitted_status?, "sent, never left unsent"
  end

  test "« Réessayer » inside the window sends on WhatsApp again, as a new attempt" do
    message = send_message(client: FakeClient.new(meta_refuses(131056)))
    client = FakeClient.new

    WhatsappClient.stub(:new, client) { post retry_message_url(message), as: :turbo_stream }

    assert message.reload.submitted_status?
    assert_equal %w[accepted refused], message.attempts.order(:id).pluck(:status).reverse
    assert_equal 1, client.calls.size
  end

  test "a lost answer: « Réessayer » only once it is flagged, settling the lost attempt" do
    message = send_message(client: FakeClient.new(:undetermined))
    post retry_message_url(message), as: :turbo_stream
    assert_response :unprocessable_entity, "too early: Meta may still answer"

    travel 11.minutes do
      client = FakeClient.new
      WhatsappClient.stub(:new, client) { post retry_message_url(message), as: :turbo_stream }

      assert_equal 1, client.calls.size
      assert_equal %w[abandoned accepted], message.attempts.order(:id).pluck(:status)
      assert message.reload.submitted_status?

      post retry_message_url(message), as: :turbo_stream
      assert_response :unprocessable_entity, "a second click sends nothing more"

      # The lost send went out after all: its webhook lands on its attempt.
      lost = message.attempts.order(:id).first
      receive_whatsapp(:status, wamid: "wamid.lost", status: "delivered", reference: lost.reference)
      assert_equal "delivered", lost.reload.status
      assert_not_equal "wamid.lost", message.reload.provider_message_id
    end
  end

  test "a failed status racing « Réessayer »: one SMS, no second WhatsApp send" do
    message = send_message
    receive_whatsapp(:status_failed, wamid: message.provider_message_id, code: 131000)
    assert message.reload.sms_channel?, "a failed message never rests in failed"

    client = FakeClient.new
    WhatsappClient.stub(:new, client) { post retry_message_url(message), as: :turbo_stream }

    assert_response :unprocessable_entity
    assert_empty client.calls
  end

  test "« Envoyer par SMS » once WhatsApp has not confirmed for 15 minutes, once" do
    message = send_message
    post send_by_sms_message_url(message), as: :turbo_stream
    assert_response :unprocessable_entity, "not before 15 minutes"

    travel 16.minutes do
      post send_by_sms_message_url(message), as: :turbo_stream
      assert_response :success
      assert message.reload.sms_channel?

      post send_by_sms_message_url(message), as: :turbo_stream
      assert_response :unprocessable_entity
    end
  end

  test "« Envoyer par SMS » after Meta refused for a while, while the window keeps « Réessayer » on WhatsApp" do
    message = send_message(client: FakeClient.new(meta_refuses(131056)))
    assert message.reload.failed_status?

    post send_by_sms_message_url(message), as: :turbo_stream

    assert_response :success
    message.reload
    assert message.sms_channel?
    assert message.submitted_status?
  end

  test "« Réessayer » then « Envoyer par SMS » on a refused message: the retry wins, nothing goes twice" do
    message = send_message(client: FakeClient.new(meta_refuses(131056)))
    WhatsappClient.stub(:new, FakeClient.new(:undetermined)) { post retry_message_url(message), as: :turbo_stream }

    post send_by_sms_message_url(message), as: :turbo_stream

    assert_response :unprocessable_entity
    assert message.reload.whatsapp_channel?
  end

  test "« Envoyer par SMS » is not for a person our SMS don't reach" do
    message = send_message
    @contact.update!(sms_refused_at: Time.current)

    travel 16.minutes do
      post send_by_sms_message_url(message), as: :turbo_stream
    end

    assert_response :unprocessable_entity
    assert message.reload.whatsapp_channel?
    assert message.submitted_status?, "left as it was"
  end

  test "agents outside the team can't send by SMS" do
    message = send_message
    sign_in(create(:user))

    travel 16.minutes do
      post send_by_sms_message_url(message), as: :turbo_stream
    end

    assert_response :forbidden
  end
end
