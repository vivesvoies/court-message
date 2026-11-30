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

class Contact < ApplicationRecord
  include Conversationalist
  has_one :conversation, dependent: :destroy, touch: true
  has_many :messages, as: :sender, dependent: nil # let the Conversation model delete the messages
  belongs_to :team
  belongs_to :notes_last_editor, class_name: "User", optional: true
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :blocked_by, class_name: "User", optional: true
  # The person on the line as WhatsApp knows them, shared by every team's
  # contact for them: their window and whether WhatsApp reaches them.
  belongs_to :whatsapp_recipient, optional: true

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

  phony_normalize :phone
  validates :phone, presence: true, uniqueness: { scope: :team_id }, phony_plausible: true
  validates :email, uniqueness: { scope: :team_id }, allow_blank: true
  # « Canal privilégié »: WhatsApp, SMS, or nil for the team's default.
  validates :preferred_channel, inclusion: { in: Team::CHANNELS }, allow_nil: true
  normalizes :preferred_channel, with: ->(channel) { channel.to_s.presence }

  before_update :update_notes_information, if: :notes_changed?
  # A corrected number is another person on WhatsApp: the link to the old
  # number's WhatsApp person goes, or replies would reach that number.
  before_update :forget_whatsapp_recipient, if: -> { phone_changed? && whatsapp_recipient_id? }

  # Contacts by phone number. A missing number matches nobody: some senders
  # have none once normalized (an alphanumeric "Free Mobile"), WhatsApp may
  # send none, and a contact saved without one must never receive their
  # messages.
  scope :with_phone, ->(phone) { phone.present? ? where(phone:) : none }

  scope :search_team, ->(team, query) { where(team:).where("name ILIKE :query OR phone ILIKE :query OR email ILIKE :query", query: "%#{query}%") }

  # The contact's conversation, created when missing. Safe when two requests
  # race for it (double submit, simultaneous inbound SMS): the unique index on
  # conversations.contact_id lets a single INSERT through, and the other
  # request picks up that conversation instead of failing.
  def find_or_create_conversation!
    conversation || Conversation.create_or_find_by!(contact: self).tap { reset_conversation }
  end

  def formatted_phone
    phone.phony_formatted(format: :national)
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

  # Statuses by which the network says whether an SMS reached the person:
  # "delivered", or a refusal. "expired" is left out: a phone off for days
  # is not a number that refuses our SMS.
  SMS_REFUSED_STATUSES = %w[rejected undeliverable].freeze
  SMS_VERDICT_STATUSES = (%w[delivered] + SMS_REFUSED_STATUSES).freeze

  # Whether our SMS reach this person, from the network's last two verdicts
  # on the SMS sent to them, in the order they were sent: two refusals in a
  # row set sms_refused_at, the next delivered SMS clears it. A retried or
  # failed-over message is the same row sent again: it counts from its
  # current attempt (provider_info.submission.at), not its creation. Recomputed from
  # the messages, never counted up, so a repeated or late report cannot
  # drift it. Run under the contact's row lock: two reports landing together
  # read each other's result. Called by Message#record_provider_status!.
  def recheck_sms_refusal!
    with_lock("FOR NO KEY UPDATE") do
      verdicts = Message.sms_channel.where(conversation_id: conversation&.id, sender_type: "User", status: SMS_VERDICT_STATUSES)
        .order(Arel.sql("COALESCE((provider_info->'submission'->>'at')::timestamptz, created_at) DESC, id DESC"))
        .limit(2).pluck(:status)

      refused_before = sms_refused?
      if verdicts.size == 2 && verdicts.all? { |status| SMS_REFUSED_STATUSES.include?(status) }
        update_columns(sms_refused_at: Time.current) if sms_refused_at.nil?
      elsif verdicts.first == "delivered" && sms_refused_at
        update_columns(sms_refused_at: nil)
      end
      # Whether an SMS can go is what the composer announces.
      conversation.broadcast_composer_channel if conversation && sms_refused? != refused_before
    end
  end

  def sms_refused?
    sms_refused_at.present?
  end

  # The channel the team starts on with this person: theirs, else the
  # team's default. Nothing checks an agreement behind it: agents choose
  # WhatsApp with the person's consent (operator's decision, 2026-11-30).
  # It decides where we write first (ChannelRouting#starts_on_whatsapp?),
  # never where we answer: a person who writes on WhatsApp is answered
  # there while the window is open, whatever is chosen here.
  def channel
    preferred_channel.presence || team.default_channel
  end

  private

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

  def forget_whatsapp_recipient
    self.whatsapp_recipient_id = nil
  end

  # Assign (rather than update_columns) so the values ride along with the
  # UPDATE that is already being written.
  def update_notes_information
    self.notes_updated_at = Time.current
    self.notes_last_editor_id = Current.user.id if Current.user
  end
end
