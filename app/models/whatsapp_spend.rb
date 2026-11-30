# What a line spent at Meta in a calendar month (Europe/Paris, the Meta
# account's time zone: our month and Meta's free tier reset together),
# counted by us before each send. Meta bills after delivery and offers no
# cap, so this row is the budget: WhatsappProvider#submit reserves a paid
# send's price on it, row-locked, before calling Meta, and two sends can't
# both slip under the limit.
#
# - Paid sends (templates, and the knock to come) are priced and count
#   against the budget (WHATSAPP_MONTHLY_BUDGET_EUR, € VAT included,
#   default 20). Free replies inside the 24-hour window cost nothing and
#   never lock this row.
# - A reservation for a send Meta refused is given back.
# - `warned_at` and `exhausted_at` say when super admins were told of 80 %
#   and 100 %: each email goes once a month (SmsGatewayHealthService).
# == Schema Information
#
# Table name: whatsapp_spends
#
#  id            :bigint           not null, primary key
#  cents         :decimal(12, 4)   default(0.0), not null
#  exhausted_at  :datetime
#  month         :date             not null
#  paid_count    :integer          default(0), not null
#  warned_at     :datetime
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  phone_line_id :bigint           not null
#
# Indexes
#
#  index_whatsapp_spends_on_phone_line_id_and_month  (phone_line_id,month) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (phone_line_id => phone_lines.id)
#
class WhatsappSpend < ApplicationRecord
  DEFAULT_BUDGET_EUR = 20
  WARN_RATIO = 0.8
  # Meta's utility rate for France, €0.0248 before VAT, with 20 % VAT,
  # rounded up: what one paid send costs.
  PAID_SEND_CENTS = 3

  belongs_to :phone_line

  validates :month, presence: true

  def self.budget_cents
    euros = BigDecimal(ENV.fetch("WHATSAPP_MONTHLY_BUDGET_EUR", DEFAULT_BUDGET_EUR).to_s, exception: false)
    (euros && euros >= 0 ? euros : DEFAULT_BUDGET_EUR) * 100
  end

  # WHATSAPP_PAID_SENDS=off, flipped from Scalingo's dashboard: no paid
  # send leaves, whatever the budget. Free replies continue.
  def self.paid_sends_off?
    ENV["WHATSAPP_PAID_SENDS"].to_s.strip.casecmp?("off")
  end

  def self.month_of(time)
    time.in_time_zone("Europe/Paris").to_date.beginning_of_month
  end

  # The line's row for the month of `at`, created when missing and locked
  # until the end of the transaction. Two first sends of the month insert
  # one row: the second insert does nothing, and both lock the winner's.
  def self.lock_for!(phone_line, at: Time.current)
    month = month_of(at)
    insert({ phone_line_id: phone_line.id, month: }, unique_by: %i[phone_line_id month])
    lock.find_by!(phone_line_id: phone_line.id, month:)
  end

  # Reserves a paid send's price, unless it would go over the budget.
  # Call on a locked row (lock_for!). Returns whether it was reserved.
  def reserve!(cents = PAID_SEND_CENTS)
    return false if self.cents + cents > self.class.budget_cents

    update!(cents: self.cents + cents, paid_count: paid_count + 1)
    true
  end

  # Gives back a reservation for a send that never left. Under its own
  # lock: it runs after Meta's answer, in another transaction.
  def self.release!(phone_line_id, month, cents = PAID_SEND_CENTS)
    where(phone_line_id:, month:).update_all([ "cents = GREATEST(cents - ?, 0), paid_count = GREATEST(paid_count - 1, 0), updated_at = ?", cents, Time.current ])
  end

  def ratio
    budget = self.class.budget_cents
    budget.zero? ? 1 : cents / budget
  end
end
