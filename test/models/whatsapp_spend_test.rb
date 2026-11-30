require "test_helper"

class WhatsappSpendTest < ActiveSupport::TestCase
  setup do
    @line = create(:phone_line)
  end

  test "one row per line and month, Paris time" do
    first = WhatsappSpend.transaction { WhatsappSpend.lock_for!(@line, at: Time.zone.parse("2026-11-30 23:30")) }
    again = WhatsappSpend.transaction { WhatsappSpend.lock_for!(@line, at: Time.zone.parse("2026-11-01 00:10")) }
    december = WhatsappSpend.transaction { WhatsappSpend.lock_for!(@line, at: Time.utc(2026, 11, 30, 23, 30)) }

    assert_equal first, again
    assert_equal Date.new(2026, 11, 1), first.month
    assert_equal Date.new(2026, 12, 1), december.month, "half past midnight in Paris is December"
  end

  test "reserves until the budget, never past it, and gives back" do
    ENV["WHATSAPP_MONTHLY_BUDGET_EUR"] = "0.07"
    spend = WhatsappSpend.lock_for!(@line)

    assert spend.reserve!
    assert spend.reserve!
    assert_not spend.reserve!, "a third would make 9 cents of 7"
    assert_equal 6, spend.reload.cents

    WhatsappSpend.release!(@line.id, spend.month)
    assert_equal 3, spend.reload.cents
    assert_equal 1, spend.paid_count
  ensure
    ENV.delete("WHATSAPP_MONTHLY_BUDGET_EUR")
  end

  test "a budget it can't read is the default one" do
    ENV["WHATSAPP_MONTHLY_BUDGET_EUR"] = "vingt"
    assert_equal 2000, WhatsappSpend.budget_cents
  ensure
    ENV.delete("WHATSAPP_MONTHLY_BUDGET_EUR")
  end

  test "the kill switch reads off in any case" do
    ENV["WHATSAPP_PAID_SENDS"] = " Off "
    assert WhatsappSpend.paid_sends_off?
    ENV["WHATSAPP_PAID_SENDS"] = "on"
    assert_not WhatsappSpend.paid_sends_off?
  ensure
    ENV.delete("WHATSAPP_PAID_SENDS")
  end
end
