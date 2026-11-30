require "test_helper"
require_relative "../support/whatsapp_sends"

# A reminder sent as a template that WhatsApp does not deliver by the end
# of its time-to-live: the cron hands it to SMS, once.
class WhatsappReminderExpiryTest < ActiveSupport::TestCase
  include WhatsappSends

  setup do
    travel_to Time.zone.local(2026, 12, 1, 8, 0)
    @conversation = reminder_conversation
    # Appointment at 14 h: time-to-live 2 hours, SMS from 10 h 10.
    @message = reminder_message(@conversation, at: Time.zone.local(2026, 12, 1, 14, 0))
    @client = FakeClient.new
    WhatsappProvider.new(client: @client).submit(@message)
    @attempt = @message.attempts.sole
    @message.reload
  end

  teardown { travel_back }

  def run_cron = WhatsappReminderExpiry.run!

  test "no delivery 10 minutes after its time-to-live: SMS takes over, once, and the person is marked unreachable" do
    travel_to Time.zone.local(2026, 12, 1, 10, 9)
    assert_empty run_cron, "late webhooks still have time"
    assert @message.reload.whatsapp_channel?

    travel_to Time.zone.local(2026, 12, 1, 10, 10)
    assert_equal({ sms: 1 }, run_cron)
    @message.reload
    assert @message.sms_channel?
    assert @message.channel_pinned?
    assert_equal "expired", @message.provider_info.dig("whatsapp_fallback", "reason")
    assert @recipient.reload.unreachable?

    assert_empty run_cron, "a second run finds nothing to take over"
    assert_equal 1, Message.where(id: @message.id, channel: "sms").count
  end

  test "a contact known to the line by its number only is marked unreachable too" do
    @contact.update_columns(whatsapp_recipient_id: nil)
    travel_to Time.zone.local(2026, 12, 1, 10, 30)

    run_cron

    assert @recipient.reload.unreachable?
  end

  test "two runs at once take it over once" do
    travel_to Time.zone.local(2026, 12, 1, 10, 30)
    stale = Message.find(@message.id)

    run_cron
    assert_nil WhatsappFallback.take_over!(stale, attempt: @attempt, reason: :expired), "the racing run matches no row"
  end

  test "a delivered reminder stays on WhatsApp" do
    receive_whatsapp(:status, wamid: @attempt.provider_message_id, status: "delivered", category: "utility", billable: true)
    travel_to Time.zone.local(2026, 12, 1, 11, 0)

    assert_empty run_cron
    assert @message.reload.whatsapp_channel?
    assert @message.delivered_status?
  end

  test "WhatsApp delivers after the SMS took over: the bubble says it arrived on both, the SMS's own status untouched" do
    travel_to Time.zone.local(2026, 12, 1, 10, 30)
    run_cron
    travel_to Time.zone.local(2026, 12, 1, 10, 40)

    receive_whatsapp(:status, wamid: @attempt.provider_message_id, status: "delivered", category: "utility", billable: true)

    @message.reload
    assert @message.sms_channel?
    assert_not @message.delivered_status?, "the SMS's delivery is the SMS's to report"
    assert_equal "delivered", @attempt.reload.status
    assert_equal "Arrivé aussi sur WhatsApp à 10 h 40.", ApplicationController.helpers.message_channel_note(@message)
  end

  test "a person our SMS don't reach: « Message non distribué », the conversation unread, no SMS" do
    @contact.update!(sms_refused_at: Time.current)
    @conversation.mark_as_read!
    travel_to Time.zone.local(2026, 12, 1, 10, 30)

    assert_equal({ undelivered: 1 }, run_cron)
    @message.reload
    assert @message.whatsapp_channel?
    assert @message.undeliverable_status?
    assert @conversation.reload.unread?
  end

  test "never an SMS less than 15 minutes before the appointment: « Rappel non remis avant le rendez-vous », unread" do
    @conversation.mark_as_read!
    travel_to Time.zone.local(2026, 12, 1, 13, 45)

    assert_equal({ expired: 1 }, run_cron)
    @message.reload
    assert @message.whatsapp_channel?
    assert @message.expired_status?
    assert_equal "Rappel non remis avant le rendez-vous.", ApplicationController.helpers.message_channel_note(@message)
    assert @conversation.reload.unread?
    assert_not @message.retryable?, "no « Réessayer »: the appointment is too close for anything to go"
    assert ApplicationController.helpers.message_status_warning?(@message)

    receive_whatsapp(:status_failed, wamid: @attempt.provider_message_id, code: 131_049)
    assert @message.reload.reminder_overtaken?, "a late failure does not offer « Réessayer » after all"
  end

  test "a send whose answer was lost is handed to SMS too, never sent on WhatsApp again" do
    message = reminder_message(@conversation, at: Time.zone.local(2026, 12, 1, 15, 0))
    WhatsappProvider.new(client: FakeClient.new(:undetermined)).submit(message)
    travel_to Time.zone.local(2026, 12, 1, 10, 30)

    assert_equal({ sms: 2 }, run_cron)
    assert message.reload.sms_channel?
    assert_equal "abandoned", message.attempts.sole.status, "settled: the lost-answer check stops ringing"
    assert_empty SmsGatewayHealthService.new.issues.map(&:to_s).grep(/without Meta's answer/)
  end

  test "an attempt an agent abandoned (its answer lost, sent again) is not the clock's: the new one is" do
    message = reminder_message(@conversation, at: Time.zone.local(2026, 12, 1, 15, 0))
    WhatsappProvider.new(client: FakeClient.new(:undetermined)).submit(message)
    lost = message.attempts.sole
    travel_to Time.zone.local(2026, 12, 1, 9, 0)
    # « Réessayer » under « Ce message est peut-être déjà parti. » (MessagesController#retry).
    lost.update!(status: "abandoned")
    message.reload.prepare_retry
    message.update!(status: :unsent, phone_line: @line)
    WhatsappProvider.new(client: FakeClient.new(:undetermined)).submit(message)
    assert_equal Time.zone.local(2026, 12, 1, 11, 0), message.attempts.pending.sole.expires_at

    travel_to Time.zone.local(2026, 12, 1, 10, 30)
    assert_equal({ sms: 1 }, run_cron, "the setup's reminder only")
    assert message.reload.whatsapp_channel?, "the abandoned attempt's time-to-live is not the message's"
  end

  test "free messages inside the window are never taken over by the clock" do
    @recipient.update!(last_inbound_at: Time.current)
    message = reminder_message(@conversation)
    WhatsappProvider.new(client: FakeClient.new).submit(message)
    travel_to Time.zone.local(2026, 12, 2, 8, 0)

    run_cron
    assert message.reload.whatsapp_channel?
  end

  test "the health check rings when the cron left an expired reminder" do
    travel_to Time.zone.local(2026, 12, 1, 10, 40)
    overdue = -> { SmsGatewayHealthService.new.issues.map(&:to_s).grep(/time-to-live/) }
    assert_match(/past their time-to-live not handed to SMS/, overdue.call.sole)

    run_cron
    assert_empty overdue.call
  end
end
