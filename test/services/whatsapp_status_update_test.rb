require "test_helper"
require_relative "../support/whatsapp_webhooks"

class WhatsappStatusUpdateTest < ActiveSupport::TestCase
  include WhatsappWebhooks

  setup do
    @line = whatsapp_line
    @recipient = create(:whatsapp_recipient, phone_line: @line, bsuid: "FR.1349120865530274191", phone: "+33639980041")
    contact = create(:contact, phone: "+33639980041", whatsapp_recipient: @recipient)
    message = create(:outbound_message, channel: :whatsapp, conversation: contact.find_or_create_conversation!,
      phone_line: @line, provider_message_id: "wamid.ours", status: :submitted)
    @attempt = create(:message_attempt, message:, provider_message_id: "wamid.ours", status: "accepted")
  end

  def status!(status, at: Time.current, **vars)
    receive_whatsapp(:status, wamid: "wamid.ours", status:, timestamp: at.to_i, **vars)
  end

  test "moves the attempt and the message along sent, delivered, read" do
    status!("sent", billable: false, category: "service")
    assert_equal "sent", @attempt.reload.status
    assert @attempt.message.reload.submitted_status?
    assert_equal "service", @attempt.billing_category
    assert_equal false, @attempt.billable

    status!("delivered")
    assert_equal "delivered", @attempt.reload.status
    assert @attempt.message.reload.delivered_status?

    status!("read")
    assert_equal "read", @attempt.reload.status
    assert @attempt.message.reload.delivered_status?
    assert @attempt.message.read_at, "« Lu »"
  end

  test "never lets a late sent or failed replace delivered" do
    status!("delivered")
    status!("sent", at: 1.minute.ago)
    receive_whatsapp(:status_failed, wamid: "wamid.ours", code: 131000)

    assert_equal "delivered", @attempt.reload.status
    assert_nil @attempt.error_code
    assert @attempt.message.reload.delivered_status?
  end

  test "keeps what Meta bills whatever the status's rank" do
    status!("delivered")
    status!("sent", at: 1.minute.ago, billable: true, category: "utility")

    assert_equal "delivered", @attempt.reload.status
    assert_equal "utility", @attempt.billing_category
    assert @attempt.billable
  end

  test "finds an attempt whose answer was lost by our reference, and adopts Meta's id" do
    lost = create(:message_attempt, message: create(:outbound_message, channel: :whatsapp))

    receive_whatsapp(:status, wamid: "wamid.adopted", status: "sent", reference: lost.reference)

    assert_equal "wamid.adopted", lost.reload.provider_message_id
    assert_equal "sent", lost.status
    assert_equal "wamid.adopted", lost.message.reload.provider_message_id
    assert lost.message.submitted_status?
  end

  test "marks the person unreachable when WhatsApp can't carry a message to their phone" do
    receive_whatsapp(:status_failed, wamid: "wamid.ours", code: 131026)

    assert_equal "failed", @attempt.reload.status
    assert_equal "131026", @attempt.error_code
    assert_equal 131026, @attempt.error_details.first["code"]
    assert @recipient.reload.unreachable?
    # SMS took over, keeping why.
    message = @attempt.message.reload
    assert message.sms_channel?
    assert message.channel_pinned?
    assert_equal "131026", message.provider_info.dig("whatsapp_fallback", "code")
  end

  test "does not mark the person unreachable for a failure older than their last message" do
    @recipient.update!(last_inbound_at: 1.minute.ago)

    receive_whatsapp(:status_failed, wamid: "wamid.ours", code: 131026, timestamp: 1.hour.ago.to_i)

    assert_not @recipient.reload.unreachable?
  end

  test "leaves other failures off the person, and never rests the message in failed" do
    receive_whatsapp(:status_failed, wamid: "wamid.ours", code: 131000)

    message = @attempt.message.reload
    assert message.sms_channel?, "SMS takes over a failed WhatsApp message"
    assert_not message.failed_status?
    assert_not @recipient.reload.unreachable?
  end

  test "clears the person's failure when a message reaches them" do
    @recipient.update!(unreachable_at: 1.hour.ago)

    status!("delivered")

    assert_not @recipient.reload.unreachable?
  end

  test "leaves a message that fell back to SMS alone: a late delivery stays on the WhatsApp attempt" do
    # As the take-over to SMS leaves it: no WhatsApp id, on its way by SMS.
    @attempt.message.update!(channel: :sms, provider_message_id: nil, status: :submitted)

    status!("delivered")

    assert_equal "delivered", @attempt.reload.status
    message = @attempt.message.reload
    assert message.submitted_status?
    assert_nil message.provider_message_id
  end

  test "leaves the message alone when the status is about an older attempt" do
    @attempt.message.update!(provider_message_id: "wamid.newer")

    status!("delivered")

    assert_equal "delivered", @attempt.reload.status
    assert @attempt.message.reload.submitted_status?
  end

  test "reports a status for a message we never sent, and applies it nowhere" do
    reported = []
    Sentry.stub(:capture_message, ->(message, **) { reported << message }) do
      event = receive_whatsapp(:status, wamid: "wamid.stolen", status: "delivered")
      assert event.processed?
    end

    assert_equal [ "WhatsApp status for a message we never sent" ], reported
    assert_equal "accepted", @attempt.reload.status
  end

  test "never adopts by a reference that is not one of ours" do
    reported = []
    Sentry.stub(:capture_message, ->(message, **) { reported << message }) do
      receive_whatsapp(:status, wamid: "wamid.other", status: "sent", reference: "1744434060")
    end

    assert_equal [ "WhatsApp status for a message we never sent" ], reported
  end
end
