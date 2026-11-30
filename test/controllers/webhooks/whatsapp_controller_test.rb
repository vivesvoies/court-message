require "test_helper"
require_relative "../../support/whatsapp_webhooks"

class Webhooks::WhatsappControllerTest < ActionDispatch::IntegrationTest
  include WhatsappWebhooks

  setup do
    @team = create(:team)
    @line = whatsapp_line(inbound_team: @team)
  end

  def post_webhook(body, signature: whatsapp_signature(body))
    headers = { "CONTENT_TYPE" => "application/json" }
    headers["X-Hub-Signature-256"] = signature if signature
    post whatsapp_webhook_path, params: body, headers:
  end

  # Subscription check

  test "answers Meta's subscription check with the challenge when the token is ours" do
    with_whatsapp_secrets do
      get whatsapp_webhook_path, params: { "hub.mode" => "subscribe", "hub.verify_token" => VERIFY_TOKEN, "hub.challenge" => "1158201444" }
    end

    assert_response :ok
    assert_equal "1158201444", response.body
  end

  test "refuses a subscription check with another token" do
    with_whatsapp_secrets do
      get whatsapp_webhook_path, params: { "hub.mode" => "subscribe", "hub.verify_token" => "guess", "hub.challenge" => "1158201444" }
    end

    assert_response :forbidden
    assert_not_includes response.body, "1158201444"
  end

  test "refuses every subscription check while no token is configured" do
    with_whatsapp_secrets(verify_token: nil) do
      get whatsapp_webhook_path, params: { "hub.mode" => "subscribe", "hub.verify_token" => "", "hub.challenge" => "1158201444" }
    end

    assert_response :forbidden
  end

  # Signature

  test "saves and processes a signed webhook: the message lands in the reception team" do
    body = whatsapp_payload(:message_text, body: "Bonjour, je dois refaire ma carte Vitale")

    with_whatsapp_secrets do
      assert_difference -> { WhatsappEvent.count } => 1, -> { Message.count } => 1 do
        post_webhook body
      end
    end

    assert_response :ok
    assert WhatsappEvent.last.processed?
    message = Message.last
    assert message.whatsapp_channel?
    assert_equal "Bonjour, je dois refaire ma carte Vitale", message.content
    assert_equal @team, message.sender.team
  end

  test "checks the signature on the raw bytes, accents escaped as Meta sends them" do
    body = whatsapp_payload(:message_text, body: "J\\u2019ai re\\u00e7u un courrier des imp\\u00f4ts")
    assert body.ascii_only?

    with_whatsapp_secrets { post_webhook body }

    assert_response :ok
    assert_equal "J’ai reçu un courrier des impôts", Message.last.content
  end

  test "refuses a webhook whose signature does not match, and keeps nothing" do
    body = whatsapp_payload(:message_text)

    with_whatsapp_secrets do
      assert_no_difference -> { WhatsappEvent.count } do
        post_webhook body, signature: whatsapp_signature(body, "another-secret")
      end
    end

    assert_response :unauthorized
  end

  test "refuses a webhook signed for another body" do
    body = whatsapp_payload(:message_text, body: "Bonjour")
    forged = body.sub("Bonjour", "Bonsoir")

    with_whatsapp_secrets do
      assert_no_difference -> { WhatsappEvent.count } do
        post_webhook forged, signature: whatsapp_signature(body)
      end
    end

    assert_response :unauthorized
  end

  test "refuses an unsigned webhook" do
    with_whatsapp_secrets do
      assert_no_difference -> { WhatsappEvent.count } do
        post_webhook whatsapp_payload(:message_text), signature: nil
      end
    end

    assert_response :unauthorized
  end

  test "reports rejected webhooks to Sentry under one fingerprint" do
    reported = []
    with_whatsapp_secrets do
      Sentry.stub(:capture_message, ->(message, **options) { reported << [ message, options ] }) do
        post_webhook whatsapp_payload(:message_text), signature: "sha256=00"
      end
    end

    assert_equal [ [ "WhatsApp webhook rejected", Webhooks::WhatsappController::REJECTION_FINGERPRINT ] ],
      reported.map { |message, options| [ message, options[:fingerprint] ] }
  end

  test "refuses every webhook while no app secret is configured, so that Meta keeps it" do
    with_whatsapp_secrets(app_secret: nil) do
      assert_no_difference -> { WhatsappEvent.count } do
        post_webhook whatsapp_payload(:message_text), signature: nil
      end
    end

    assert_response :internal_server_error
  end

  test "refuses a signed body that is not a JSON object" do
    with_whatsapp_secrets do
      assert_no_difference -> { WhatsappEvent.count } do
        post_webhook "[1, 2]"
      end
    end

    assert_response :bad_request
  end

  test "answers 500 when the webhook cannot be saved, so that Meta sends it again" do
    with_whatsapp_secrets do
      WhatsappEvent.stub(:record!, ->(*) { raise ActiveRecord::ConnectionNotEstablished }) do
        post_webhook whatsapp_payload(:message_text)
      end
    end

    assert_response :internal_server_error
  end

  # Idempotency

  test "creates one message when Meta delivers the same webhook twice" do
    body = whatsapp_payload(:message_text)

    with_whatsapp_secrets do
      assert_difference -> { Message.count } => 1, -> { WhatsappEvent.count } => 1 do
        2.times { post_webhook body }
      end
    end

    assert_response :ok
  end

  test "creates one message when the same message comes back in another webhook" do
    wamid = "wamid.HBgLMzM2Mzk5ODAwNDEVAgASGBQzQUE5"

    with_whatsapp_secrets do
      assert_difference -> { Message.count } => 1, -> { WhatsappEvent.count } => 2 do
        post_webhook whatsapp_payload(:message_text, wamid:)
        post_webhook whatsapp_payload(:message_text, wamid:, name: "Samira Haddad")
      end
    end

    assert WhatsappEvent.all.all?(&:processed?)
  end

  # Lines

  test "keeps a webhook for a line we don't know, routes nothing, and says why" do
    body = whatsapp_payload(:message_text, phone_number_id: "999999999999999")

    with_whatsapp_secrets do
      assert_no_difference -> { Message.count } do
        assert_difference -> { WhatsappEvent.count } => 1 do
          post_webhook body
        end
      end
    end

    assert_response :ok
    event = WhatsappEvent.last
    assert_not event.processed?
    assert_match "phone_number_id \"999999999999999\"", event.error
  end

  # Statuses

  test "applies statuses that arrive out of order by rank" do
    attempt = create(:message_attempt, provider_message_id: "wamid.out-of-order", status: "accepted")
    attempt.message.update!(provider_message_id: "wamid.out-of-order", status: :submitted)
    now = Time.current.to_i

    with_whatsapp_secrets do
      post_webhook whatsapp_payload(:status, wamid: "wamid.out-of-order", status: "read", timestamp: now)
      post_webhook whatsapp_payload(:status, wamid: "wamid.out-of-order", status: "sent", timestamp: now - 5)
      post_webhook whatsapp_payload(:status, wamid: "wamid.out-of-order", status: "delivered", timestamp: now - 3)
    end

    assert_equal "read", attempt.reload.status
    assert attempt.message.reload.delivered_status?
  end

  test "reports a status for a message we never sent, and keeps the webhook" do
    reported = []
    with_whatsapp_secrets do
      Sentry.stub(:capture_message, ->(message, **options) { reported << [ message, options[:fingerprint] ] }) do
        post_webhook whatsapp_payload(:status, wamid: "wamid.not-ours", status: "sent")
      end
    end

    assert_response :ok
    assert_includes reported, [ "WhatsApp status for a message we never sent", [ "whatsapp-status-unknown-message" ] ]
    assert WhatsappEvent.last.processed?
  end
end
