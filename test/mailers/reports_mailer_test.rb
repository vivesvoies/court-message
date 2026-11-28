require "test_helper"

class ReportsMailerTest < ActionMailer::TestCase
  setup do
    @line = create(:gateway_phone_line, modem_details: { "drops_24h" => 2, "minutes_down_24h" => 7 })
    create(:outbound_message, conversation: create(:conversation), phone_line: @line, status: :undeliverable,
           provider_info: { "delivery_report" => { "code" => 0x65 } })
  end

  test "sends the week's report to confirmed super admins only" do
    admin = create(:user, role: :super_admin)
    create(:user, role: :super_admin, confirmed_at: nil)
    create(:user, role: :site_admin)

    mail = ReportsMailer.weekly(WeeklyDeliveryReport.new)

    assert_equal [ admin.email ], mail.to
    assert_match "envois de la semaine", mail.subject
    body = mail.text_part.body.to_s
    assert_includes body, @line.phone.phony_formatted(format: :national)
    assert_includes body, "Refusés par le réseau : 1 (codes 0x65×1)"
    assert_includes body, "2 perte(s), 7 min hors d’atteinte"
    assert_includes mail.html_part.body.to_s, "0x65×1"
  end

  test "sends nothing when there is no super admin" do
    assert_emails(0) { ReportsMailer.weekly(WeeklyDeliveryReport.new).deliver_now }
  end
end
