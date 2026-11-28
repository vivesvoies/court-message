require "test_helper"
require_relative "../../../support/vonage_webhook_signing"

class Webhooks::Vonage::InboundMessagesControllerTest < ActionDispatch::IntegrationTest
  include VonageWebhookSigning

  setup do
    @previous_strategy = :transaction
    @user = create(:user)
    @contact = create(:contact)
    sign_in @user
  end

  test "should accept POST requests" do
    DatabaseCleaner.strategy = :truncation

    assert_difference([ "Message.count" ]) do
      post vonage_inbound_messages_path, params: { to: fake_number, from: @contact.phone, text: "abc" }
    end

    assert_response :success
  ensure
    DatabaseCleaner.strategy = @previous_strategy
  end

  test "should take SMS from unknown numbers, for the line's reception team" do
    team = create(:team)
    line = create(:phone_line, inbound_team: team)

    assert_difference("team.contacts.count", 1) do
      post vonage_inbound_messages_path, params: { to: line.phone.delete_prefix("+"), from: "33639980002", text: "abc" }
    end
    assert_response :created
    assert team.contacts.last.unidentified?
  end

  test "should not lose SMS from unknown numbers on a line without a reception team" do
    create(:user, role: :super_admin)

    assert_emails(1) do
      post vonage_inbound_messages_path, params: { to: fake_number, from: "33639980002", text: "abc" }
    end
    assert_response :created
  end


  test "should refuse POST requests without required params" do
    DatabaseCleaner.strategy = :truncation

    assert_raise(ActionController::ParameterMissing) do
      post vonage_inbound_messages_path, params: { content: "hello" }
    end
  ensure
    DatabaseCleaner.strategy = @previous_strategy
  end

  test "should mark conversation as unread" do
    DatabaseCleaner.strategy = :truncation

    contact = create(:contact, :with_conversation)
    conversation = contact.conversation
    assert conversation.read?

    post vonage_inbound_messages_path, params: { to: fake_number, from: contact.phone, text: "abc" }
    assert conversation.reload.unread?
  ensure
    DatabaseCleaner.strategy = @previous_strategy
  end

  test "should set Conversation#last_message on create" do
    DatabaseCleaner.strategy = :truncation
    post vonage_inbound_messages_path, params: { to: fake_number, from: @contact.phone, text: "def" }

    assert_equal "def", @contact.conversation.last_message.content
  ensure
    DatabaseCleaner.strategy = @previous_strategy
  end

  test "should accept correctly signed requests when a signature secret is configured" do
    DatabaseCleaner.strategy = :truncation

    with_signature_secret do
      body = { to: fake_number, from: @contact.phone, text: "signed" }.to_json

      assert_difference([ "Message.count" ]) do
        post vonage_inbound_messages_path, params: body, headers: signed_webhook_headers(body)
      end
      assert_response :created
    end
  ensure
    DatabaseCleaner.strategy = @previous_strategy
  end

  test "should refuse unsigned requests when a signature secret is configured" do
    with_signature_secret do
      assert_no_difference([ "Message.count" ]) do
        post vonage_inbound_messages_path, params: { to: fake_number, from: @contact.phone, text: "abc" }
      end
      assert_response :unauthorized
    end
  end

  test "should refuse requests signed with the wrong secret" do
    with_signature_secret do
      body = { to: fake_number, from: @contact.phone, text: "abc" }.to_json

      post vonage_inbound_messages_path, params: body, headers: signed_webhook_headers(body, secret: "wrong-secret")
      assert_response :unauthorized
    end
  end

  test "should refuse requests whose payload does not match the signed payload_hash" do
    with_signature_secret do
      body = { to: fake_number, from: @contact.phone, text: "tampered" }.to_json
      other_hash = Digest::SHA256.hexdigest("something else")

      post vonage_inbound_messages_path, params: body, headers: signed_webhook_headers(body, payload_hash: other_hash)
      assert_response :unauthorized
    end
  end

  test "should report rejected webhooks to Sentry at warning level" do
    reported = []

    with_signature_secret do
      Sentry.stub(:capture_message, ->(message, **opts) { reported << [ message, opts ] }) do
        post vonage_inbound_messages_path, params: { to: fake_number, from: @contact.phone, text: "abc" }
      end
    end

    assert_response :unauthorized
    message, opts = reported.sole
    assert_match(/signature rejected/, message)
    assert_equal :warning, opts[:level]
    assert_equal Webhooks::Vonage::Authentication::REJECTION_FINGERPRINT, opts[:fingerprint]
    assert_equal "no bearer token", opts.dig(:extra, :reason)
  end

  test "should refuse tokens carrying no payload_hash claim" do
    with_signature_secret do
      body = { to: fake_number, from: @contact.phone, text: "unbound" }.to_json

      assert_no_difference([ "Message.count" ]) do
        post vonage_inbound_messages_path, params: body, headers: signed_webhook_headers(body, omit_payload_hash: true)
      end
      assert_response :unauthorized
    end
  end

  # Until VONAGE_SIGNATURE_SECRET is provisioned the webhook stays open by
  # design, so that messages are not lost on deploy. That makes this the code
  # path actually running in production today, and the Sentry alert is the only
  # thing distinguishing "deliberately open" from "silently unauthenticated".
  test "should accept unsigned requests and report to Sentry when no signature secret is configured" do
    DatabaseCleaner.strategy = :truncation
    captured = []

    Sentry.stub(:capture_message, ->(message) { captured << message }) do
      assert_difference([ "Message.count" ]) do
        post vonage_inbound_messages_path, params: { to: fake_number, from: @contact.phone, text: "unsigned" }
      end
    end

    assert_response :created
    assert_equal 1, captured.size
    assert_match(/NOT authenticated/, captured.first)
  ensure
    DatabaseCleaner.strategy = @previous_strategy
  end
end
