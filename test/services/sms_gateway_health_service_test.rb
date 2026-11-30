require "test_helper"

class SmsGatewayHealthServiceTest < ActiveSupport::TestCase
  def setup
    @gateway = create(:sms_gateway, last_seen_at: Time.current)
    @line = create(:gateway_phone_line, sms_gateway: @gateway,
                   modem_ok: true, last_modem_check_at: Time.current)
    @conversation = create(:conversation)
  end

  def test_healthy_fleet_has_no_issues
    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_reports_gateways_that_stopped_polling
    @gateway.update!(last_seen_at: 10.minutes.ago)

    issues = SmsGatewayHealthService.new.issues

    assert(issues.any? { |issue| issue.subject.include?(@gateway.name) && issue.message.include?("not polling") })
  end

  def test_reports_gateways_that_never_polled
    @gateway.update!(last_seen_at: nil)

    assert(SmsGatewayHealthService.new.issues.any? { |issue| issue.message.include?("never seen") })
  end

  def test_ignores_gateways_with_only_inactive_lines
    @gateway.update!(last_seen_at: nil)
    @line.update!(active: false)

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_reports_unhealthy_modems
    @line.update!(modem_ok: false, modem_details: { "error" => "ERR_TIMEOUT" })

    issues = SmsGatewayHealthService.new.issues

    assert(issues.any? { |issue| issue.message.include?("modem reported unhealthy") && issue.message.include?("ERR_TIMEOUT") })
  end

  def test_reports_stale_modem_checks
    @line.update!(last_modem_check_at: 1.hour.ago)

    assert(SmsGatewayHealthService.new.issues.any? { |issue| issue.message.include?("no modem check") })
  end

  def test_warns_about_a_modem_that_keeps_dropping_off
    @line.update!(modem_details: { "drops_24h" => 5, "minutes_down_24h" => 3 })

    issue = SmsGatewayHealthService.new.issues.find { |i| i.message.include?("out of reach") }

    assert(issue)
    assert_equal(:warning, issue.severity)
    assert_includes(issue.message, "5 time(s), 3 minute(s)")
  end

  def test_warns_about_a_modem_out_of_reach_too_long
    @line.update!(modem_details: { "drops_24h" => 1, "minutes_down_24h" => 15 })

    assert(SmsGatewayHealthService.new.issues.any? { |i| i.message.include?("out of reach") })
  end

  def test_ignores_a_few_short_drops_and_older_gateways
    @line.update!(modem_details: { "drops_24h" => 4, "minutes_down_24h" => 14 })
    assert_empty(SmsGatewayHealthService.new.issues)

    @line.update!(modem_details: { "signal_percent" => 60 })
    assert_empty(SmsGatewayHealthService.new.issues, "a gateway that does not report outages yet")
  end

  def test_does_not_double_report_modems_when_the_gateway_is_down
    @gateway.update!(last_seen_at: 1.hour.ago)
    @line.update!(modem_ok: false)

    issues = SmsGatewayHealthService.new.issues

    assert_equal(1, issues.size)
    assert(issues.first.message.include?("not polling"))
  end

  def test_reports_a_loopback_sms_that_never_came_back
    @line.update!(loopback_enabled: true, loopback_requested_at: 2.hours.ago)

    issue = SmsGatewayHealthService.new.issues.find { |i| i.message.include?("loopback") }

    assert(issue)
    assert_equal(:error, issue.severity)
  end

  def test_gives_a_loopback_an_hour_and_forgets_it_once_back
    @line.update!(loopback_enabled: true, loopback_requested_at: 10.minutes.ago)
    assert_empty(SmsGatewayHealthService.new.issues)

    @line.update!(loopback_requested_at: 2.hours.ago, loopback_confirmed_at: 2.hours.ago + 20.seconds)
    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_reports_unclaimed_queued_messages
    create(:outbound_message, conversation: @conversation, phone_line: @line,
           outbound_uuid: SecureRandom.uuid, created_at: 20.minutes.ago)

    issues = SmsGatewayHealthService.new.issues

    assert(issues.any? { |issue| issue.message.include?("unclaimed") })
  end

  def test_reports_stale_claims
    create(:outbound_message, conversation: @conversation, phone_line: @line,
           outbound_uuid: SecureRandom.uuid, claimed_at: 30.minutes.ago)

    issues = SmsGatewayHealthService.new.issues

    assert(issues.any? { |issue| issue.message.include?("never acknowledged") })
  end

  def test_reports_failure_streaks
    3.times do
      create(:outbound_message, conversation: @conversation, phone_line: @line,
             outbound_uuid: SecureRandom.uuid, claimed_at: 5.minutes.ago, status: :failed)
    end

    issues = SmsGatewayHealthService.new.issues

    assert(issues.any? { |issue| issue.message.include?("failed sends") })
  end

  def test_ignores_isolated_failures
    create(:outbound_message, conversation: @conversation, phone_line: @line,
           outbound_uuid: SecureRandom.uuid, claimed_at: 5.minutes.ago, status: :failed)

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_reports_bursts_of_messages_the_network_refused
    [ 0x65, 0x65, 0x41 ].each { |code| sent_message(status: :undeliverable, code:) }

    issue = SmsGatewayHealthService.new.issues.find { |i| i.message.include?("refused by the network") }

    assert(issue, "a line whose messages all bounce must raise an alert, even though the modem sent them fine")
    assert_equal(:error, issue.severity)
    assert_includes(issue.subject, @line.phone)
    assert_includes(issue.message, "3 messages")
    assert_includes(issue.message, "0x65×2, 0x41×1")
  end

  def test_counts_every_kind_of_refusal_on_any_provider
    vonage = create(:phone_line)
    %i[rejected expired undeliverable].each { |status| sent_message(status:, line: vonage) }

    issue = SmsGatewayHealthService.new.issues.find { |i| i.message.include?("refused by the network") }

    assert(issue)
    assert_includes(issue.subject, vonage.phone)
    assert_not_includes(issue.message, "network status", "Vonage refusals carry no network code")
  end

  def test_ignores_a_few_refusals
    2.times { sent_message(status: :undeliverable) }

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_ignores_refusals_older_than_the_window
    3.times { sent_message(status: :undeliverable, at: 2.hours.ago) }

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_ignores_refusals_on_inactive_lines
    3.times { sent_message(status: :undeliverable) }
    @line.update!(active: false)

    assert_empty(SmsGatewayHealthService.new.issues.select { |i| i.message.include?("refused") })
  end

  def test_reports_gateway_messages_that_never_got_a_status_report
    3.times { sent_message(status: :submitted, at: 7.hours.ago) }

    issue = SmsGatewayHealthService.new.issues.find { |i| i.message.include?("without a status report") }

    assert(issue)
    assert_equal(:warning, issue.severity)
  end

  def test_gives_reports_time_and_forgets_messages_the_gateway_gave_up_on
    3.times { sent_message(status: :submitted, at: 1.hour.ago) }
    3.times { sent_message(status: :submitted, at: 4.days.ago) }

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_does_not_expect_status_reports_from_other_providers
    vonage = create(:phone_line)
    3.times { sent_message(status: :submitted, at: 7.hours.ago, line: vonage) }

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_reports_messages_handed_to_a_provider_without_an_answer
    lost = create(:outbound_message, conversation: @conversation, phone_line: @line, status: :unsent, outbound_uuid: nil,
                  provider_info: { "submission" => { "reference" => SecureRandom.uuid, "at" => 20.minutes.ago.utc.iso8601 } })

    issue = SmsGatewayHealthService.new.issues.find { |i| i.message.include?("without its answer being saved") }

    assert(issue)
    assert_equal(:error, issue.severity)
    assert_includes(issue.message, "1 message(s)")
    lost.update_columns(provider_info: { "submission" => { "at" => 1.minute.ago.utc.iso8601 } })
    assert_empty(SmsGatewayHealthService.new.issues, "a send in progress is not an alert")
  end

  def test_says_which_unanswered_submissions_are_safe_to_resend
    create(:outbound_message, conversation: @conversation, phone_line: @line, status: :unsent, outbound_uuid: nil,
           provider_info: { "submission" => { "at" => 20.minutes.ago.utc.iso8601 } })
    vonage = create(:phone_line)
    create(:outbound_message, conversation: @conversation, phone_line: vonage, status: :unsent, outbound_uuid: nil,
           provider_info: { "submission" => { "at" => 20.minutes.ago.utc.iso8601 } })

    messages = SmsGatewayHealthService.new.issues.select { |i| i.message.include?("without its answer") }.to_h { |i| [ i.subject, i.message ] }

    assert_includes(messages["line #{@line.phone}"], "never reached the gateway")
    assert_includes(messages["line #{vonage.phone}"], "may have gone out")
  end

  def test_reports_orphaned_gateway_lines
    @line.update_columns(sms_gateway_id: nil)

    issues = SmsGatewayHealthService.new.issues

    assert(issues.any? { |issue| issue.message.include?("no gateway attached") })
  end

  private

  def sent_message(status:, code: nil, at: 5.minutes.ago, line: @line)
    create(:outbound_message, conversation: @conversation, phone_line: line, status:,
           outbound_uuid: SecureRandom.uuid, claimed_at: at, updated_at: at,
           provider_info: code ? { "delivery_report" => { "code" => code } } : nil)
  end
end

# The line is shared with WhatsApp, which has its own checks: a WhatsApp
# message counted here would raise false SMS alarms and hide real ones.
class SmsGatewayHealthServiceIgnoresWhatsappTest < ActiveSupport::TestCase
  def setup
    @gateway = create(:sms_gateway, last_seen_at: Time.current)
    @line = create(:gateway_phone_line, sms_gateway: @gateway, modem_ok: true, last_modem_check_at: Time.current)
    @conversation = create(:conversation)
  end

  def test_in_the_unclaimed_queue
    whatsapp_message(outbound_uuid: SecureRandom.uuid, created_at: 20.minutes.ago)

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_in_stale_claims
    whatsapp_message(outbound_uuid: SecureRandom.uuid, claimed_at: 30.minutes.ago)

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_in_failure_streaks
    3.times { whatsapp_message(outbound_uuid: SecureRandom.uuid, claimed_at: 5.minutes.ago, status: :failed) }

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_in_refusals_by_the_network
    3.times { whatsapp_message(status: :undeliverable, updated_at: 5.minutes.ago) }

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_in_missing_status_reports
    3.times { whatsapp_message(status: :submitted, claimed_at: 7.hours.ago, updated_at: 7.hours.ago) }

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  def test_in_unanswered_submissions
    whatsapp_message(status: :unsent, provider_info: { "submission" => { "at" => 20.minutes.ago.utc.iso8601 } })

    assert_empty(SmsGatewayHealthService.new.issues)
  end

  private

  def whatsapp_message(**attributes)
    create(:outbound_message, conversation: @conversation, phone_line: @line, channel: :whatsapp, **attributes)
  end
end
