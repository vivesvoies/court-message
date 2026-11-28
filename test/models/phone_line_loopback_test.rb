require "test_helper"

class PhoneLineLoopbackTest < ActiveSupport::TestCase
  setup do
    @line = create(:gateway_phone_line, loopback_enabled: true)
    @eleven = Time.zone.parse("2026-11-30 11:00")
  end

  test "asks for a loopback once a day, during office hours, when enabled" do
    assert @line.loopback_due?(@eleven)
    assert_not @line.loopback_due?(Time.zone.parse("2026-11-30 08:30")), "not during the morning reminders"
    assert_not @line.loopback_due?(Time.zone.parse("2026-11-30 17:00"))

    @line.request_loopback!(@eleven)
    assert_not @line.loopback_due?(@eleven + 2.hours), "once a day"
    assert @line.loopback_due?(@eleven + 1.day)

    @line.update!(loopback_enabled: false)
    assert_not @line.loopback_due?(@eleven + 1.day)
  end

  test "confirms only the code it asked for, once" do
    code = @line.request_loopback!(@eleven)

    assert_not @line.confirm_loopback!("nope", @eleven + 1.minute)
    assert @line.confirm_loopback!(code, @eleven + 1.minute)
    assert_not @line.confirm_loopback!(code, @eleven + 2.minutes), "used up"
  end

  test "is overdue when the loopback has not come back within the hour" do
    code = @line.request_loopback!(@eleven)

    assert_not @line.loopback_overdue?(@eleven + 30.minutes)
    assert @line.loopback_overdue?(@eleven + 61.minutes)

    @line.confirm_loopback!(code, @eleven + 2.hours)
    assert_not @line.loopback_overdue?(@eleven + 3.hours)
  end

  test "a newer request makes the previous confirmation stale" do
    @line.confirm_loopback!(@line.request_loopback!(@eleven), @eleven + 1.minute)
    @line.request_loopback!(@eleven + 1.day)

    assert @line.loopback_overdue?(@eleven + 1.day + 61.minutes)
  end
end
