require "test_helper"
require_relative "../../../support/vonage_webhook_signing"

class Webhooks::Vonage::StatusesControllerTest < ActionDispatch::IntegrationTest
  include VonageWebhookSigning

  setup do
    @user = create(:user)
    @team = @user.teams.first
    @contact = create(:contact, :with_conversation, team: @team)
    @conversation = @contact.conversation

    @message = create(:outbound_message, conversation: @conversation, outbound_uuid: SecureRandom.uuid, status: :submitted)
  end

  test "should update message status" do
    post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: "delivered" }
    assert_response :ok
    assert_equal "delivered", @message.reload.status
  end

  # Vonage only ever sends SMS: a report naming a WhatsApp message is not about it.
  test "should never apply a Vonage status to a WhatsApp message" do
    @message.update_columns(channel: "whatsapp")

    post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: "failed" }

    assert_response :too_early
    assert_equal "submitted", @message.reload.status
  end

  test "should never adopt a WhatsApp message by its reference" do
    reference = SecureRandom.uuid
    @message.update_columns(channel: "whatsapp", outbound_uuid: nil, provider_info: { "submission" => { "reference" => reference } })

    post vonage_statuses_path, params: { message_uuid: SecureRandom.uuid, client_ref: reference, status: "failed" }

    assert_response :too_early
    assert_nil @message.reload.outbound_uuid
  end

  test "should return too early if message is not found" do
    post vonage_statuses_path, params: { message_uuid: SecureRandom.uuid, status: "delivered" }
    assert_response :too_early
  end

  test "should return too early if message_uuid is missing" do
    post vonage_statuses_path, params: { status: "delivered" }
    assert_response :too_early
  end

  test "should handle failed outbound message submission" do
    post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: "failed" }

    assert_equal "failed", @message.reload.status
    assert_response :ok
  end

  test "should keep a delivered message delivered when Vonage's submitted arrives late" do
    @message.update!(status: :delivered)

    post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: "submitted" }

    assert_response :ok
    assert_equal "delivered", @message.reload.status
  end

  test "should keep why the provider rejected a message" do
    # As Vonage's Messages API sends it (JSON body).
    body = {
      message_uuid: @message.outbound_uuid, status: "rejected", channel: "sms",
      error: { type: "https://developer.vonage.com/api-errors/messages#1340", title: 1340, detail: "The message was rejected by the carrier" },
      destination: { network_code: "20801" }
    }.to_json

    post vonage_statuses_path, params: body, headers: { "Content-Type" => "application/json" }

    assert_response :ok
    @message.reload
    assert_equal "rejected", @message.status
    assert_equal(
      { "error" => { "type" => "https://developer.vonage.com/api-errors/messages#1340", "title" => 1340, "detail" => "The message was rejected by the carrier" },
        "network_code" => "20801" },
      @message.provider_info["delivery_report"]
    )
  end

  test "should keep what the message already knew about its provider" do
    @message.update!(provider_info: { "message_uuid" => @message.outbound_uuid })

    post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: "delivered", destination: { network_code: "20815" } }

    assert_equal({ "message_uuid" => @message.outbound_uuid, "delivery_report" => { "network_code" => "20815" } }, @message.reload.provider_info)
  end

  test "should store nothing extra when the callback carries no details" do
    post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: "delivered", error: "not a hash" }

    assert_nil @message.reload.provider_info
  end

  test "should find a message whose Vonage uuid was never saved by the reference sent with it" do
    reference = SecureRandom.uuid
    @message.update_columns(outbound_uuid: nil, status: "unsent", provider_info: { "submission" => { "reference" => reference } })
    vonage_uuid = SecureRandom.uuid

    post vonage_statuses_path, params: { message_uuid: vonage_uuid, client_ref: reference, status: "delivered" }

    assert_response :ok
    @message.reload
    assert_equal "delivered", @message.status
    assert_equal vonage_uuid, @message.outbound_uuid, "adopted, so the next callbacks match directly"
  end

  test "should not match a message that has no uuid yet when the callback carries none" do
    @message.update_columns(outbound_uuid: nil, status: "unsent")

    post vonage_statuses_path, params: { status: "delivered" }

    assert_response :too_early
    assert_equal "unsent", @message.reload.status
  end

  test "should not move a message's uuid on the strength of its reference" do
    reference = SecureRandom.uuid
    @message.update_columns(provider_info: { "submission" => { "reference" => reference } })

    post vonage_statuses_path, params: { message_uuid: SecureRandom.uuid, client_ref: reference, status: "delivered" }

    assert_response :too_early
    assert_equal "submitted", @message.reload.status
  end

  test "should not take a late callback of a retried attempt for the new one" do
    old_reference = SecureRandom.uuid
    @message.update_columns(status: "undeliverable", provider_info: { "submission" => { "reference" => old_reference } })
    @message.reload.prepare_retry
    @message.update!(status: :unsent)

    post vonage_statuses_path, params: { message_uuid: SecureRandom.uuid, client_ref: old_reference, status: "delivered" }

    assert_response :too_early
    assert_equal "unsent", @message.reload.status
    assert_equal old_reference, @message.provider_info["attempts"].last["reference"], "kept with the attempt it belongs to"
  end

  test "should refuse unknown statuses" do
    post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: "bogus" }

    assert_response :unprocessable_entity
    assert_equal "submitted", @message.reload.status
  end

  test "should refuse internal statuses" do
    %w[inbound unsent deleted].each do |status|
      post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: }

      assert_response :unprocessable_entity
      assert_equal "submitted", @message.reload.status
    end
  end

  test "should accept correctly signed requests when a signature secret is configured" do
    with_signature_secret do
      body = { message_uuid: @message.outbound_uuid, status: "delivered" }.to_json

      post vonage_statuses_path, params: body, headers: signed_webhook_headers(body)
      assert_response :ok
      assert_equal "delivered", @message.reload.status
    end
  end

  test "should refuse unsigned requests when a signature secret is configured" do
    with_signature_secret do
      post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: "delivered" }

      assert_response :unauthorized
      assert_equal "submitted", @message.reload.status
    end
  end

  # See the equivalent test on Webhooks::Vonage::InboundMessagesControllerTest: this is the path
  # that runs in production until the signature secret is provisioned.
  test "should accept unsigned requests and report to Sentry when no signature secret is configured" do
    captured = []

    Sentry.stub(:capture_message, ->(message) { captured << message }) do
      post vonage_statuses_path, params: { message_uuid: @message.outbound_uuid, status: "delivered" }
    end

    assert_response :ok
    assert_equal "delivered", @message.reload.status
    assert_equal 1, captured.size
    assert_match(/NOT authenticated/, captured.first)
  end
end
