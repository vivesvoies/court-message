# == Schema Information
#
# Table name: contacts
#
#  id                   :bigint           not null, primary key
#  blocked_at           :datetime
#  email                :string
#  name                 :string
#  notes                :text
#  notes_updated_at     :datetime
#  origin               :string           default("agent"), not null
#  phone                :string
#  sender_name          :string
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  blocked_by_id        :bigint
#  created_by_id        :bigint
#  notes_last_editor_id :bigint
#  team_id              :bigint           not null
#
# Indexes
#
#  index_contacts_on_blocked_by_id            (blocked_by_id)
#  index_contacts_on_created_by_id            (created_by_id)
#  index_contacts_on_notes_last_editor_id     (notes_last_editor_id)
#  index_contacts_on_phone                    (phone)
#  index_contacts_on_team_id                  (team_id)
#  index_contacts_on_team_id_and_phone        (team_id,phone) UNIQUE
#  index_contacts_on_team_id_and_sender_name  (team_id, lower((sender_name)::text)) UNIQUE WHERE (sender_name IS NOT NULL)
#  index_contacts_unidentified_by_team        (team_id) WHERE (((origin)::text = 'inbound'::text) AND ((name IS NULL) OR ((name)::text = ''::text)) AND (blocked_at IS NULL))
#
# Foreign Keys
#
#  fk_rails_...  (blocked_by_id => users.id)
#  fk_rails_...  (created_by_id => users.id)
#  fk_rails_...  (notes_last_editor_id => users.id)
#  fk_rails_...  (team_id => teams.id)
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

  def test_a_named_sender_has_a_name_instead_of_a_number
    team = create(:team)
    immersion = create(:contact, :named_sender, team:, name: nil)

    assert_equal("ImmerFacile", immersion.identifier)
    assert(immersion.conversation.persisted?, "its conversation, for its pages")
    assert_not(immersion.reachable?)
    assert_not(build(:contact, :named_sender, team:, sender_name: "Autre", phone: "+33639980001").valid?, "a number too")
    assert_not(build(:contact, :named_sender, team:, sender_name: " immerfacile ").valid?, "the same name in the same team")
    assert(build(:contact, :named_sender).valid?, "the same name in another team")
    assert_not(build(:contact, phone: nil, sender_name: "  ").valid?, "neither")
    assert_not(build(:contact, :named_sender, sender_name: "06 39 98 00 55").valid?, "a person's number, routed as one")
    assert(build(:contact, :named_sender, sender_name: "2050").valid?, "a short number")
  end

  def test_two_named_senders_saved_with_an_empty_phone_share_a_team
    team = create(:team)
    create(:contact, :named_sender, team:, phone: "")

    other = create(:contact, :named_sender, team:, sender_name: "AutreSvc", phone: "")

    assert_nil(other.phone)
  end

  def test_a_contact_never_becomes_or_stops_being_a_named_sender
    person = create(:contact)
    assert_not(person.update(phone: nil, sender_name: "ImmerFacile"), "a person with messages to send")

    immersion = create(:contact, :named_sender)
    assert_not(immersion.update(sender_name: nil, phone: "+33639980001"))
    assert(immersion.reload.update(name: "Immersion"), "other fields still change")
  end

  def test_finds_a_named_sender_by_its_name
    immersion = create(:contact, :named_sender, name: nil)

    assert_equal([ immersion ], Contact.search_team(immersion.team, "immerfa").to_a)
  end
end
