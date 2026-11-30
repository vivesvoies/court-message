# == Schema Information
#
# Table name: whatsapp_recipients
#
#  id              :bigint           not null, primary key
#  bsuid           :string
#  last_inbound_at :datetime
#  opt_in_source   :string
#  opted_in_at     :datetime
#  phone           :string
#  profile_name    :string
#  stopped_at      :datetime
#  unreachable_at  :datetime
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  opted_in_by_id  :bigint
#  phone_line_id   :bigint           not null
#  stopped_by_id   :bigint
#
# Indexes
#
#  index_whatsapp_recipients_on_opted_in_by_id           (opted_in_by_id)
#  index_whatsapp_recipients_on_phone_line_id_and_bsuid  (phone_line_id,bsuid) UNIQUE WHERE (bsuid IS NOT NULL)
#  index_whatsapp_recipients_on_phone_line_id_and_phone  (phone_line_id,phone) UNIQUE WHERE (phone IS NOT NULL)
#  index_whatsapp_recipients_on_stopped_by_id            (stopped_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (opted_in_by_id => users.id)
#  fk_rails_...  (phone_line_id => phone_lines.id)
#  fk_rails_...  (stopped_by_id => users.id)
#
require "test_helper"

class WhatsappRecipientTest < ActiveSupport::TestCase
  setup do
    @line = create(:phone_line)
  end

  test "one person per line, by WhatsApp id and by number" do
    create(:whatsapp_recipient, phone_line: @line, bsuid: "FR.1", phone: "+33639980001")

    assert_not(build(:whatsapp_recipient, phone_line: @line, bsuid: "FR.1", phone: nil).valid?)
    assert_not(build(:whatsapp_recipient, phone_line: @line, bsuid: "FR.2", phone: "06 39 98 00 01").valid?)
    assert(build(:whatsapp_recipient, bsuid: "FR.1", phone: "+33639980001").valid?, "another line is another account")
    assert_raises(ActiveRecord::RecordNotUnique) do
      build(:whatsapp_recipient, phone_line: @line, bsuid: "FR.1", phone: nil).save(validate: false)
    end
    assert_raises(ActiveRecord::RecordNotUnique) do
      build(:whatsapp_recipient, phone_line: @line, bsuid: nil, phone: "+33639980001").save(validate: false)
    end
  end

  test "known by WhatsApp id alone, or by number alone, but not by neither" do
    assert(create(:whatsapp_recipient, phone_line: @line, phone: nil).valid?, "WhatsApp may send no number")
    assert(create(:whatsapp_recipient, phone_line: @line, bsuid: nil).valid?, "an advisor's tick before any message")
    assert_not(build(:whatsapp_recipient, bsuid: " ", phone: nil).valid?)
    assert_raises(ActiveRecord::StatementInvalid) do
      build(:whatsapp_recipient, bsuid: nil, phone: nil).save(validate: false)
    end
  end

  test "keeps the number in E.164" do
    assert_equal("+33639980001", create(:whatsapp_recipient, phone: "06 39 98 00 01").phone)
  end

  test "an advisor's tick says who ticked" do
    recipient = build(:whatsapp_recipient, opted_in_at: Time.current, opt_in_source: "desk")
    assert_not(recipient.valid?)

    recipient.opted_in_by = create(:user)
    assert(recipient.valid?)
    assert_not(build(:whatsapp_recipient, opted_in_at: Time.current).valid?, "an agreement says where it came from")
    assert_not(build(:whatsapp_recipient, opted_in_at: Time.current, opt_in_source: "sms").valid?)
  end

  test "an agreement holds until a stop, or a year without a message" do
    now = Time.current
    recipient = build(:whatsapp_recipient, opted_in_at: 2.years.ago, opt_in_source: "message", last_inbound_at: 1.month.ago)

    assert_not(build(:whatsapp_recipient).opted_in?(now))
    assert(recipient.opted_in?(now))

    recipient.last_inbound_at = 13.months.ago
    assert_not(recipient.opted_in?(now), "the number may have changed hands")

    recipient.last_inbound_at = 1.day.ago
    recipient.stopped_at = 1.hour.ago
    assert_not(recipient.opted_in?(now))
  end

  test "the free window lasts 24 hours after the person's last message" do
    now = Time.current

    assert_not(build(:whatsapp_recipient).window_open?(now))
    assert(build(:whatsapp_recipient, last_inbound_at: 23.hours.ago).window_open?(now))
    assert_not(build(:whatsapp_recipient, last_inbound_at: 25.hours.ago).window_open?(now))
  end

  test "contacts of every team point at the one person on the line" do
    recipient = create(:whatsapp_recipient, phone_line: @line)
    contacts = create_list(:contact, 2, whatsapp_recipient: recipient)

    assert_equal(contacts.sort, recipient.contacts.sort)
    recipient.destroy!
    assert(contacts.all? { |contact| contact.reload.whatsapp_recipient_id.nil? })
  end

  test "free replies need the window, and no stop since their last message" do
    recipient = build(:whatsapp_recipient, last_inbound_at: 2.hours.ago)
    assert(recipient.free_reply_possible?)

    recipient.stopped_at = 1.hour.ago
    assert_not(recipient.free_reply_possible?)

    recipient.last_inbound_at = 1.minute.ago
    assert(recipient.free_reply_possible?, "they wrote again after the stop")
  end

  test "a stop is ticked and unticked by an agent" do
    agent = create(:user)
    recipient = create(:whatsapp_recipient, phone_line: @line)

    recipient.stop!(by: agent)
    assert_equal(agent, recipient.reload.stopped_by)
    stopped_at = recipient.stopped_at
    recipient.stop!(by: create(:user))
    assert_equal([ agent, stopped_at ], [ recipient.reload.stopped_by, recipient.stopped_at ], "the first stop stays")

    recipient.unstop!
    assert_not(recipient.reload.stopped?)
    assert_nil(recipient.stopped_by)
  end

  test "an advisor's tick is an agreement from the desk, never over the person's own" do
    advisor = create(:user)
    recipient = create(:whatsapp_recipient, phone_line: @line)

    recipient.opt_in_at_desk!(by: advisor)
    assert(recipient.reload.desk_opt_in?)
    assert_equal(advisor, recipient.opted_in_by)
    recipient.withdraw_desk_opt_in!
    assert_nil(recipient.reload.opted_in_at)

    wrote = create(:whatsapp_recipient, phone_line: @line, opted_in_at: 1.day.ago, opt_in_source: "message")
    wrote.opt_in_at_desk!(by: advisor)
    wrote.withdraw_desk_opt_in!
    assert_equal("message", wrote.reload.opt_in_source, "their own agreement is theirs")
    assert(wrote.opted_in_at)
  end

  test "finds or creates a contact's person on a line, by the contact's number" do
    contact = create(:contact, phone: "+33639980042")

    recipient = WhatsappRecipient.transaction { WhatsappRecipient.lock_for_contact!(contact, @line) }

    assert_equal("+33639980042", recipient.phone)
    assert_equal(recipient, contact.reload.whatsapp_recipient)
    assert_equal(recipient, WhatsappRecipient.for_contact(contact, @line))
    assert_nil(WhatsappRecipient.for_contact(contact, create(:phone_line)), "another line, another person")
  end
end
