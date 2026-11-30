require "test_helper"

class Gateway::V1::MessagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @gateway, @token = SmsGateway.provision!(name: "raspi-test")
    @line = create(:gateway_phone_line, sms_gateway: @gateway)
    @contact = create(:contact, :with_conversation)
    @message = create(:outbound_message, conversation: @contact.conversation, phone_line: @line,
                      outbound_uuid: SecureRandom.uuid, claimed_at: Time.current)
  end

  test "should refuse requests without a token" do
    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "submitted" }

    assert_response :unauthorized
    assert_equal("unsent", @message.reload.status)
  end

  test "should record the gateway's send outcome" do
    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "submitted" }, headers: auth_header

    assert_response :ok
    assert_equal("submitted", @message.reload.status)
  end

  test "should record delivery updates" do
    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "delivered" }, headers: auth_header

    assert_response :ok
    assert_equal("delivered", @message.reload.status)
  end

  # A gateway only ever sends SMS: a report under a WhatsApp message's uuid is
  # not about it.
  test "should never apply a gateway status to a WhatsApp message" do
    @message.update_columns(channel: "whatsapp", status: "submitted")

    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "failed" }, headers: auth_header

    assert_response :not_found
    assert_equal("submitted", @message.reload.status)
  end

  # The daemon holds a delivery report back until "submitted" is acked, but a
  # retried "submitted" must still never undo what the network reported.
  test "should keep a final status when a late submitted arrives" do
    @message.update!(status: :delivered)

    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "submitted" }, headers: auth_header

    assert_response :ok
    assert_equal("delivered", @message.reload.status)
  end

  test "should record a failed delivery after submitted" do
    @message.update!(status: :submitted)

    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "undeliverable" }, headers: auth_header

    assert_response :ok
    assert_equal("undeliverable", @message.reload.status)
  end

  test "should keep the network's code behind a final status" do
    @message.update!(status: :submitted, provider_info: { "fallback" => { "from" => "x" } })

    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "undeliverable", code: 65 }, headers: auth_header

    assert_response :ok
    @message.reload
    assert_equal("undeliverable", @message.status)
    assert_equal(65, @message.provider_info.dig("delivery_report", "code"))
    assert_equal({ "from" => "x" }, @message.provider_info["fallback"], "what was there stays")
  end

  test "should ignore a code that is not a number" do
    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "delivered", code: "x" }, headers: auth_header

    assert_response :ok
    assert_nil(@message.reload.provider_info&.dig("delivery_report"))
  end

  test "should reject statuses outside the whitelist" do
    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "deleted" }, headers: auth_header

    assert_response :unprocessable_entity
    assert_equal("unsent", @message.reload.status)
  end

  test "should return not found for unknown messages" do
    patch gateway_v1_message_path(SecureRandom.uuid), params: { status: "submitted" }, headers: auth_header

    assert_response :not_found
  end

  test "should not touch messages belonging to another gateway" do
    other_gateway, other_token = SmsGateway.provision!(name: "raspi-other")
    create(:gateway_phone_line, sms_gateway: other_gateway)

    patch gateway_v1_message_path(@message.outbound_uuid), params: { status: "submitted" },
          headers: { "Authorization" => "Bearer #{other_token}" }

    assert_response :not_found
    assert_equal("unsent", @message.reload.status)
  end

  private

  def auth_header
    { "Authorization" => "Bearer #{@token}" }
  end
end
