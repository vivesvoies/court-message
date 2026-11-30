# == Schema Information
#
# Table name: contacts
#
#  id                    :bigint           not null, primary key
#  blocked_at            :datetime
#  email                 :string
#  name                  :string
#  notes                 :text
#  notes_updated_at      :datetime
#  origin                :string           default("agent"), not null
#  phone                 :string
#  preferred_channel     :string
#  sms_refused_at        :datetime
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  blocked_by_id         :bigint
#  created_by_id         :bigint
#  notes_last_editor_id  :bigint
#  team_id               :bigint           not null
#  whatsapp_recipient_id :bigint
#
# Indexes
#
#  index_contacts_on_blocked_by_id          (blocked_by_id)
#  index_contacts_on_created_by_id          (created_by_id)
#  index_contacts_on_notes_last_editor_id   (notes_last_editor_id)
#  index_contacts_on_phone                  (phone)
#  index_contacts_on_team_id                (team_id)
#  index_contacts_on_team_id_and_phone      (team_id,phone) UNIQUE
#  index_contacts_on_whatsapp_recipient_id  (whatsapp_recipient_id) WHERE (whatsapp_recipient_id IS NOT NULL)
#  index_contacts_unidentified_by_team      (team_id) WHERE (((origin)::text = 'inbound'::text) AND ((name IS NULL) OR ((name)::text = ''::text)) AND (blocked_at IS NULL))
#
# Foreign Keys
#
#  fk_rails_...  (blocked_by_id => users.id)
#  fk_rails_...  (created_by_id => users.id)
#  fk_rails_...  (notes_last_editor_id => users.id)
#  fk_rails_...  (team_id => teams.id)
#  fk_rails_...  (whatsapp_recipient_id => whatsapp_recipients.id)
#

require "test_helper"

class ContactTest < ActiveSupport::TestCase
  def test_destruction
    @contact = create(:contact)
    @conversation = @contact.create_conversation
    @message = create(:outbound_message, sender: @contact, conversation: @contact.conversation)

    @contact.destroy

    assert_raises(ActiveRecord::RecordNotFound) { Contact.find(@contact.id) }
    assert_raises(ActiveRecord::RecordNotFound) { Conversation.find(@conversation.id) }
    assert_raises(ActiveRecord::RecordNotFound) { Message.find(@message.id) }
  end

  def test_email_validations
    @contact = create(:contact)

    assert_raises(ActiveRecord::RecordInvalid) {
      create(:contact, email: @contact.email, team: @contact.team)
    }

    @contact_same_email_diff_team = create(:contact, email: @contact.email)
    assert(@contact_same_email_diff_team.valid?)

    @contact_no_email = create(:contact, email: nil)
    assert(@contact_no_email.valid?)

    @contact_no_email_2 = create(:contact, email: nil)
    assert(@contact_no_email_2.valid?)

    @contact_blank_email = create(:contact, email: "")
    assert(@contact_blank_email.valid?)

    @contact_blank_email_2 = create(:contact, email: "")
    assert(@contact_blank_email_2.valid?)
  end

  def test_phone_validations
    @contact = create(:contact)
    assert(@contact.valid?)

    assert_raises(ActiveRecord::RecordInvalid) {
      create(:contact, phone: @contact.phone, team: @contact.team)
    }

    @contact_same_phone_diff_team = create(:contact, phone: @contact.phone)
    assert(@contact_same_phone_diff_team.valid?)

    assert_raises(ActiveRecord::RecordInvalid) {
      create(:contact, phone: " ")
    }

    assert_raises(ActiveRecord::RecordInvalid) {
      create(:contact, phone: nil)
    }
  end

  def test_phone_number_plausibility_and_normalization
    @contact = build(:contact)

    # Vonage format
    @contact.phone = "33612345678"
    assert @contact.valid?
    assert_equal @contact.phone, "+33612345678"

    # e164 format
    @contact.phone = "+33612345678"
    assert @contact.valid?
    assert_equal @contact.phone, "+33612345678"

    # French hybrid
    @contact.phone = "+33(0)612345678"
    assert @contact.valid?
    assert_equal @contact.phone, "+33612345678"

    # French national
    @contact.phone = "0612345678"
    assert @contact.valid?
    assert_equal @contact.phone, "+33612345678"

    # French, space formatted
    @contact.phone = "06 12 34 56 78"
    assert @contact.valid?
    assert_equal @contact.phone, "+33612345678"

    # French, period formatted
    @contact.phone = "06.12.34.56.78"
    assert @contact.valid?
    assert_equal @contact.phone, "+33612345678"

    # Missing a digit
    @contact.phone = "061234567"
    assert @contact.invalid?

    # Neither cc nor 0
    @contact.phone = "16 12 34 56 78"
    assert @contact.invalid?

    # Both cc and 0. Perhaps should be handled by a before_validation callback?
    @contact.phone = "330612345678"
    assert @contact.invalid?
  end

  def test_having_same_contact_multiple_teams
    contact = create(:contact)
    team = contact.team
    other_team = create(:team)

    other_contact = build(:contact, email: contact.email, name: contact.name, phone: contact.phone, team: other_team)
    assert other_contact.valid?
    assert_nothing_raised { other_contact.save }
  end

  def test_notes_last_editor_update
    user = create(:user)
    contact = create(:contact)

    assert_nil contact.notes_last_editor

    Current.user = user
    contact.update(notes: "Updated notes")

    assert_equal user, contact.reload.notes_last_editor
  end

  def test_created_by_association
    user = create(:user)
    contact = create(:contact, created_by: user)

    assert_equal user, contact.created_by
  end

  def test_find_or_create_conversation_creates_the_missing_conversation
    contact = create(:contact)

    conversation = contact.find_or_create_conversation!

    assert(conversation.persisted?)
    assert_equal(conversation, contact.reload.conversation)
  end

  def test_find_or_create_conversation_reuses_one_created_by_a_concurrent_request
    contact = create(:contact)
    assert_nil(contact.conversation) # this request checked first...
    concurrent = Conversation.create!(contact_id: contact.id) # ...another one created it meanwhile

    assert_equal(concurrent, contact.find_or_create_conversation!)
    assert_equal(1, Conversation.where(contact_id: contact.id).count)
  end

  test "a missing phone number matches no contact" do
    contact = create(:contact)
    contact.update_columns(phone: nil)

    assert_empty(Contact.with_phone(nil))
    assert_empty(Contact.with_phone(""))
    assert_equal([ contact ], Contact.where(phone: nil).to_a, "the row a nil lookup would find")
  end
end

class ContactChannelTest < ActiveSupport::TestCase
  test "the person's channel, else the team's default, SMS for every team unless said otherwise" do
    contact = create(:contact)
    assert_equal "sms", contact.channel

    contact.team.update!(default_channel: "whatsapp")
    assert_equal "whatsapp", contact.channel

    contact.update!(preferred_channel: "sms")
    assert_equal "sms", contact.channel
  end

  test "a channel is WhatsApp, SMS, or blank for the team's default" do
    contact = create(:contact)

    contact.update!(preferred_channel: "")
    assert_nil contact.preferred_channel
    assert_not build(:contact, preferred_channel: "pigeon").valid?
    assert_not build(:team, default_channel: "pigeon").valid?
    assert_not build(:team, default_channel: nil).valid?
  end
end

# Two SMS in a row refused by the network mark the contact; the next
# delivered SMS clears the mark. Driven through the status reports, as the
# gateway and Vonage deliver them.
class ContactSmsRefusalTest < ActiveSupport::TestCase
  setup do
    @contact = create(:contact, :with_conversation)
  end

  def sms(status, at: Time.current, channel: :sms)
    message = create(:outbound_message, conversation: @contact.conversation, status: :submitted, created_at: at, channel:)
    message.record_provider_status!(status)
    message
  end

  test "two refusals in a row mark the contact" do
    sms(:undeliverable, at: 2.minutes.ago)
    assert_nil(@contact.reload.sms_refused_at, "one refusal is not enough")

    sms(:rejected, at: 1.minute.ago)
    assert(@contact.reload.sms_refused?)
  end

  test "the next delivered SMS clears the mark" do
    sms(:undeliverable, at: 3.minutes.ago)
    sms(:undeliverable, at: 2.minutes.ago)
    marked_at = @contact.reload.sms_refused_at

    sms(:undeliverable, at: 90.seconds.ago)
    assert_equal(marked_at, @contact.reload.sms_refused_at, "a third refusal keeps the first date")

    sms(:delivered, at: 1.minute.ago)
    assert_nil(@contact.reload.sms_refused_at)
  end

  test "a delivered SMS between two refusals breaks the row" do
    sms(:undeliverable, at: 3.minutes.ago)
    sms(:delivered, at: 2.minutes.ago)
    sms(:undeliverable, at: 1.minute.ago)

    assert_nil(@contact.reload.sms_refused_at)
  end

  test "the row is in the order the SMS were sent, not the order the reports came" do
    older = create(:outbound_message, conversation: @contact.conversation, status: :submitted, created_at: 3.minutes.ago)
    sms(:undeliverable, at: 2.minutes.ago)
    sms(:undeliverable, at: 1.minute.ago)

    older.record_provider_status!(:delivered)

    assert(@contact.reload.sms_refused?, "a late report on an older SMS says nothing about the newer ones")
  end

  # « Réessayer » sends the same row again: its new attempt is the newest SMS.
  test "a retried SMS counts from its new attempt" do
    first = sms(:undeliverable, at: 3.minutes.ago)
    sms(:undeliverable, at: 2.minutes.ago)
    assert(@contact.reload.sms_refused?)

    first.update_columns(status: "submitted", provider_info: { "submission" => { "at" => 1.minute.ago.utc.iso8601 } })
    first.record_provider_status!(:delivered)

    assert_nil(@contact.reload.sms_refused_at)
  end

  test "an expired SMS or a modem failure is not a refusal" do
    sms(:expired, at: 2.minutes.ago)
    sms(:failed, at: 1.minute.ago)
    sms(:undeliverable)

    assert_nil(@contact.reload.sms_refused_at)
  end

  # A WhatsApp message that could not be delivered says nothing about SMS.
  test "WhatsApp messages do not count" do
    sms(:undeliverable, at: 2.minutes.ago, channel: :whatsapp)
    sms(:undeliverable, at: 1.minute.ago)
    assert_nil(@contact.reload.sms_refused_at)

    sms(:undeliverable, at: 3.minutes.ago)
    @contact.reload.update_columns(sms_refused_at: 1.hour.ago)
    sms(:delivered, channel: :whatsapp)
    assert(@contact.reload.sms_refused?, "a delivered WhatsApp message does not clear it")
  end

  test "messages the person sent do not count" do
    2.times { create(:inbound_message, sender: @contact, conversation: @contact.conversation, status: :undeliverable) }
    sms(:undeliverable)

    assert_nil(@contact.reload.sms_refused_at)
  end

  test "a corrected number leaves the old number's WhatsApp person" do
    recipient = create(:whatsapp_recipient, phone: "+33639980041")
    contact = create(:contact, phone: "+33639980041", whatsapp_recipient: recipient)

    contact.update!(name: "Autre nom")
    assert_equal recipient, contact.reload.whatsapp_recipient

    contact.update!(phone: "+33639980042")
    assert_nil contact.reload.whatsapp_recipient_id
  end
end
