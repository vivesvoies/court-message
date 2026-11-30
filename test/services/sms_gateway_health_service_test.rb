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

  def test_reports_whatsapp_webhooks_left_unprocessed
    create(:whatsapp_event, received_at: 11.minutes.ago, error: "item 0 (message): boom")
    create(:whatsapp_event, received_at: 2.minutes.ago)
    create(:whatsapp_event, received_at: 1.hour.ago, processed_at: 1.hour.ago)

    issues = SmsGatewayHealthService.new.issues.select { |issue| issue.subject == "whatsapp" }

    assert_equal 1, issues.size
    assert_equal :error, issues.first.severity
    assert_match "1 webhook(s) unprocessed", issues.first.message
  end

  def test_reports_a_whatsapp_line_that_heard_nothing_for_three_working_days
    travel_to Time.zone.local(2026, 11, 30, 10, 0) do # a Monday
      silent = create(:phone_line, whatsapp_phone_number_id: "111")
      heard = create(:phone_line, whatsapp_phone_number_id: "222")
      create(:phone_line, whatsapp_phone_number_id: "333", active: false)
      about = ->(id) { { "entry" => [ { "changes" => [ { "field" => "messages", "value" => { "metadata" => { "phone_number_id" => id } } } ] } ] } }
      # Wednesday 10:00 is three working days ago; Tuesday is older.
      create(:whatsapp_event, payload: about.("111"), received_at: Time.zone.local(2026, 11, 24, 18), processed_at: Time.current)
      create(:whatsapp_event, payload: about.("222"), received_at: Time.zone.local(2026, 11, 25, 11), processed_at: Time.current)

      issues = SmsGatewayHealthService.new.issues.select { |issue| issue.message.include?("no WhatsApp webhook") }

      assert_equal [ "line #{silent.phone}" ], issues.map(&:subject)
      assert_equal :warning, issues.first.severity
      assert_match "2026-11-25T10:00:00", issues.first.message
      assert_not_includes issues.map(&:subject), "line #{heard.phone}"
    end
  end

  private

  def whatsapp_message(**attributes)
    create(:outbound_message, conversation: @conversation, phone_line: @line, channel: :whatsapp, **attributes)
  end
end

class SmsGatewayHealthServiceWhatsappTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  setup do
    @line = create(:phone_line, whatsapp_phone_number_id: "1065")
    @message = create(:outbound_message, phone_line: @line, channel: :whatsapp)
  end

  def issues_about(text)
    SmsGatewayHealthService.new.issues.select { |issue| issue.message.include?(text) }
  end

  test "reports a WhatsApp send whose answer was lost, after 10 minutes" do
    create(:message_attempt, message: @message, created_at: 11.minutes.ago)
    create(:message_attempt, message: create(:outbound_message, phone_line: @line, channel: :whatsapp), created_at: 1.minute.ago)

    issues = issues_about("without Meta's answer")

    assert_equal [ "line #{@line.phone}" ], issues.map(&:subject)
    assert_match "1 WhatsApp send(s)", issues.first.message
  end

  test "reports a send Meta accepted that no status followed, after 10 minutes" do
    create(:message_attempt, message: @message, status: "accepted", created_at: 11.minutes.ago)
    create(:message_attempt, message: create(:outbound_message, phone_line: @line, channel: :whatsapp), status: "sent", created_at: 11.minutes.ago)

    assert_equal 1, issues_about("without any status webhook").size
  end

  test "reports a line where Meta switched WhatsApp off" do
    @line.pause_whatsapp!("Meta error 190")

    assert_equal 1, issues_about("WhatsApp switched off").size
  end

  test "warns at 80 % of the month's budget and errs at 100 %, emailing super admins once each" do
    create(:user, role: "super_admin")
    spend = WhatsappSpend.lock_for!(@line)
    spend.update!(cents: 1700)

    assert_emails 1 do
      2.times { assert_equal :warning, issues_about("of the month's budget").sole.severity }
    end

    spend.update!(cents: 2000)
    assert_emails 1 do
      2.times { assert_equal :error, issues_about("paid sends stopped").sole.severity }
    end
  end

  test "reports an SMS that took over a WhatsApp message but never reached its provider" do
    @message.update_columns(channel: "sms", status: "unsent", updated_at: 3.minutes.ago,
      provider_info: { "whatsapp_fallback" => { "at" => 3.minutes.ago.utc.iso8601 } })

    assert_equal 1, issues_about("never handed to the SMS provider").size
  end

  test "reports files people sent that were not fetched after an hour, while Meta still has them" do
    received = ->(status, at) { create(:inbound_message, phone_line: @line, channel: :whatsapp, media_status: status, created_at: at) }
    received.call("pending", 61.minutes.ago)
    received.call("failed", 2.days.ago)
    received.call("pending", 59.minutes.ago)
    received.call("pending", 8.days.ago)
    received.call("refused", 2.hours.ago)
    received.call("attached", 2.hours.ago)

    issues = issues_about("WhatsApp file(s) not fetched")

    assert_equal 1, issues.size
    assert_match "2 WhatsApp file(s) not fetched for over 1 hour (1 still tried, 1 given up", issues.first.message
  end

  test "reports production keeping files on the container's disk once a line has WhatsApp" do
    assert_empty issues_about("container's disk"), "not outside production"

    Rails.configuration.x.media_storage_must_last = true
    assert_equal 1, issues_about("container's disk").size
    @line.update!(whatsapp_phone_number_id: nil)
    assert_empty issues_about("container's disk"), "no WhatsApp, no file"
  ensure
    Rails.configuration.x.media_storage_must_last = nil
  end

  test "reports jobs waiting for over 5 minutes, and jobs that failed, when jobs go to Solid Queue" do
    job = SolidQueue::Job.create!(queue_name: "default", class_name: "WhatsappMediaFetchJob", arguments: "{}")
    ActiveJob::Base.stub(:queue_adapter_name, "solid_queue") do
      assert_empty issues_about("job(s) waiting")

      SolidQueue::ReadyExecution.where(job_id: job.id).update_all(created_at: 6.minutes.ago)
      assert_equal 1, issues_about("job(s) waiting").size

      SolidQueue::FailedExecution.create!(job:, error: { exception_class: "RuntimeError", message: "x", backtrace: [] })
      assert_equal 1, issues_about("job(s) failed").size
    end
    assert_empty issues_about("job(s) waiting"), "not where jobs don't go to Solid Queue"
  end

  test "a file Meta no longer has is a warning, not an error" do
    create(:inbound_message, phone_line: @line, channel: :whatsapp, media_status: "failed", created_at: 2.days.ago)

    assert_equal [ :warning ], issues_about("WhatsApp file(s) not fetched").map(&:severity)
  end
end
