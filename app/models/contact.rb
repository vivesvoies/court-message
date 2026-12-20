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

class Contact < ApplicationRecord
  include Conversationalist
  has_one :conversation, dependent: :destroy, touch: true
  has_many :messages, as: :sender, dependent: nil # let the Conversation model delete the messages
  belongs_to :team
  belongs_to :notes_last_editor, class_name: "User", optional: true
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :blocked_by, class_name: "User", optional: true

  # Who brought the contact in: an agent, or an SMS from a number nobody had
  # saved (see InboundRouting). The latter stays "unidentified", in the
  # team's "Expéditeurs inconnus" list, until an agent names it.
  enum :origin, { agent: "agent", inbound: "inbound" }, suffix: true

  scope :unidentified, -> { inbound_origin.where(name: [ nil, "" ]) }
  scope :blocked, -> { where.not(blocked_at: nil) }
  scope :not_blocked, -> { where(blocked_at: nil) }
  # Neither blocked nor waiting to be named.
  scope :in_directory, -> { not_blocked.where("contacts.origin <> 'inbound' OR COALESCE(contacts.name, '') <> ''") }

  after_commit :update_team_lists, if: :team_lists_changed?
  # Its pages need a conversation, and a super admin creates it in Avo,
  # before its first SMS.
  after_create :find_or_create_conversation!, if: :named_sender?

  # A named sender (« ImmerFacile ») writes under a name, not a number: the
  # team sees its SMS (see InboundRouting) but cannot answer it. It has a
  # sender name or a phone number, never both.
  normalizes :sender_name, with: ->(name) { name.strip.presence }
  # Avo saves an empty field as "", which the unique (team_id, phone) index
  # would then see twice in a team with two named senders.
  normalizes :phone, with: ->(phone) { phone.presence }
  scope :named_sender, ->(name) { where("lower(contacts.sender_name) = ?", name.to_s.strip.downcase) }

  phony_normalize :phone
  validates :phone, presence: true, uniqueness: { scope: :team_id }, phony_plausible: true, unless: :named_sender?
  validates :phone, absence: true, if: :named_sender?
  validates :sender_name, uniqueness: { scope: :team_id, case_sensitive: false }, allow_nil: true
  # Set once, at creation: a contact that had a number may have messages
  # queued or to retry, which must never go out without one.
  validate :sender_name_unchanged, on: :update
  # Such a sender is routed as a phone number, so it would never match.
  validate :sender_name_not_a_number, if: :named_sender?
  validates :email, uniqueness: { scope: :team_id }, allow_blank: true

  before_update :update_notes_information, if: :notes_changed?

  scope :search_team, ->(team, query) { where(team:).where("name ILIKE :query OR phone ILIKE :query OR email ILIKE :query OR sender_name ILIKE :query", query: "%#{query}%") }

  # The contact's conversation, created when missing. Safe when two requests
  # race for it (double submit, simultaneous inbound SMS): the unique index on
  # conversations.contact_id lets a single INSERT through, and the other
  # request picks up that conversation instead of failing.
  def find_or_create_conversation!
    conversation || Conversation.create_or_find_by!(contact: self).tap { reset_conversation }
  end

  def formatted_phone
    phone&.phony_formatted(format: :national)
  end

  def named_sender?
    sender_name.present?
  end

  # Whether the team can text this contact: a named sender has no number.
  def reachable?
    !named_sender?
  end

  def unidentified?
    inbound_origin? && name.blank?
  end

  def blocked?
    blocked_at.present?
  end

  # The team stops hearing from this number: its conversation leaves every
  # list, and its next SMS are ignored (see InboundRouting).
  def block!(by:)
    update!(blocked_at: Time.current, blocked_by: by)
  end

  def unblock!
    update!(blocked_at: nil, blocked_by: nil)
  end

  private

  def sender_name_not_a_number
    errors.add(:sender_name, :looks_like_phone) if InboundRouting.person?(sender_name)
  end

  def sender_name_unchanged
    errors.add(:sender_name, :readonly) if sender_name_changed?
  end

  # Naming, blocking or unblocking a contact moves its conversation between
  # the team's lists, and changes the count of unknown senders.
  def team_lists_changed?
    return inbound_origin? if previously_new_record? || destroyed?

    saved_change_to_name? || saved_change_to_blocked_at? || saved_change_to_origin?
  end

  def update_team_lists
    team&.broadcast_unknown_senders_count
    # A new contact's conversation reaches its list with its first message.
    conversation&.broadcast_relist unless destroyed? || previously_new_record?
  end

  # Assign (rather than update_columns) so the values ride along with the
  # UPDATE that is already being written.
  def update_notes_information
    self.notes_updated_at = Time.current
    self.notes_last_editor_id = Current.user.id if Current.user
  end
end
