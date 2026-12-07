# What each active phone line did over a week: how many messages went out,
# what became of them, how many came in, and for SIM gateway lines the
# modem's state. Sent to super admins every Monday (rake reports:weekly):
# the trend, not the incidents, which go to Sentry as they happen.
class WeeklyDeliveryReport
  REFUSED_STATUSES = %w[rejected undeliverable expired].freeze

  Line = Struct.new(:phone_line, :sent, :delivered, :refused, :refusal_codes, :failed,
                    :unconfirmed, :pending, :received, keyword_init: true) do
    def delivered_share
      sent.zero? ? nil : (100.0 * delivered / sent).round
    end
  end

  attr_reader :from, :to

  def initialize(to: Time.current)
    @to = to
    @from = to - 7.days
  end

  def lines
    @lines ||= PhoneLine.active.order(:id).map { |line| line_report(line) }
  end

  private

  def line_report(line)
    # SMS only: WhatsApp messages on the same line fail and arrive their own way.
    messages = line.messages.sms_channel.where(created_at: from...to)
    outbound = messages.where(sender_type: "User").to_a
    refused = outbound.select { |message| REFUSED_STATUSES.include?(message.status) }
    pending = outbound.select(&:delivery_pending?)

    Line.new(
      phone_line: line,
      sent: outbound.size,
      delivered: outbound.count(&:delivered_status?),
      refused: refused.size,
      refusal_codes: refused.filter_map { |message| message.provider_info&.dig("delivery_report", "code") }.tally,
      failed: outbound.count(&:failed_status?),
      unconfirmed: pending.count { |message| message.delivery_unconfirmed?(to) },
      pending: pending.count { |message| !message.delivery_unconfirmed?(to) },
      received: messages.where.not(sender_type: "User").count
    )
  end
end
