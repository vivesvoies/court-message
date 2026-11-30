require "test_helper"

class WeeklyDeliveryReportTest < ActiveSupport::TestCase
  setup do
    @line = create(:gateway_phone_line, modem_details: { "drops_24h" => 2, "minutes_down_24h" => 7 })
    @conversation = create(:conversation)
    @now = Time.current
  end

  def sent(status, at: 1.day.ago, code: nil, **attributes)
    create(:outbound_message, conversation: @conversation, phone_line: @line, status:, created_at: at,
           provider_info: code ? { "delivery_report" => { "code" => code } } : nil, **attributes)
  end

  test "counts what became of the week's messages on each line" do
    3.times { sent(:delivered) }
    sent(:undeliverable, code: 0x65)
    sent(:expired, code: 0x46)
    sent(:failed)
    sent(:submitted, at: 2.days.ago)
    sent(:submitted, at: 5.minutes.ago)
    create(:inbound_message, conversation: @conversation, phone_line: @line, created_at: 1.day.ago)
    sent(:delivered, at: 8.days.ago)

    line = WeeklyDeliveryReport.new(to: @now).lines.find { |report| report.phone_line == @line }

    assert_equal 8, line.sent, "the message of 8 days ago is last week's"
    assert_equal 3, line.delivered
    assert_equal 38, line.delivered_share
    assert_equal 2, line.refused
    assert_equal({ 0x65 => 1, 0x46 => 1 }, line.refusal_codes)
    assert_equal 1, line.failed
    assert_equal 1, line.unconfirmed
    assert_equal 1, line.pending
    assert_equal 1, line.received
  end

  # The line also carries WhatsApp, which gets its own section: counted here,
  # a WhatsApp failure would read as an SMS refused by the network.
  test "counts SMS only" do
    sent(:delivered)
    sent(:undeliverable, channel: :whatsapp)
    create(:inbound_message, conversation: @conversation, phone_line: @line, created_at: 1.day.ago, channel: :whatsapp)

    line = WeeklyDeliveryReport.new(to: @now).lines.find { |report| report.phone_line == @line }

    assert_equal 1, line.sent
    assert_equal 0, line.refused
    assert_equal 0, line.received
  end

  test "leaves inactive lines out" do
    @line.update!(active: false)

    assert_not_includes WeeklyDeliveryReport.new.lines.map(&:phone_line), @line
  end
end
