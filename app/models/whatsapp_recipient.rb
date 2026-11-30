# A person on one of our lines, as WhatsApp knows them: whether they agreed
# to hear from us there, whether they asked us to stop, and whether
# WhatsApp still reaches them. Contacts are per team and point here, so a
# stop holds for every team on the line.
#
# - `bsuid`: WhatsApp's business-scoped id for the person, in every webhook;
#   stored from the first one, since a webhook may carry no number.
# - `phone`: their number, E.164, when known.
# - Agreement: `opted_in_at`, from their first message (`message`) or an
#   advisor's tick with the person present (`desk`, with who ticked).
#   Stopping (`stopped_at`, by an agent) wins over it.
# - `last_inbound_at`: their last WhatsApp message, which opens the 24-hour
#   window for free replies.
# - `unreachable_at`: a WhatsApp send failed or expired since then; cleared
#   by their next message or a delivery. Reminders then go by SMS.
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
class WhatsappRecipient < ApplicationRecord
  OPT_IN_SOURCES = %w[message desk].freeze
  # Free replies are possible this long after the person's last message.
  WINDOW = 24.hours
  # Numbers get reassigned: an agreement lapses this long after the
  # person's last message, or after the advisor's tick if they never wrote.
  AGREEMENT_LAPSES_AFTER = 12.months

  belongs_to :phone_line
  belongs_to :opted_in_by, class_name: "User", optional: true
  belongs_to :stopped_by, class_name: "User", optional: true
  has_many :contacts, dependent: :nullify

  phony_normalize :phone
  validates :phone, phony_plausible: true, uniqueness: { scope: :phone_line_id }, allow_nil: true
  validates :bsuid, uniqueness: { scope: :phone_line_id }, allow_nil: true
  validate :identified
  validates :opt_in_source, inclusion: { in: OPT_IN_SOURCES }, allow_nil: true
  validates :opt_in_source, presence: true, if: :opted_in_at?
  validates :opted_in_by, presence: true, if: -> { opt_in_source == "desk" && opted_in_at_changed? }
  normalizes :bsuid, with: ->(bsuid) { bsuid.to_s.strip.presence }

  # The person a WhatsApp message comes from, row-locked until the end of
  # the transaction: found by BSUID, then by phone, else created. Webhooks
  # for the same person are thus handled one at a time, and two webhooks for
  # a new person create one row (the insert does nothing on conflict, the
  # lookup that follows finds the winner's row).
  #
  # A phone found under another BSUID is a new WhatsApp account on that
  # number (a number given to someone else) or a regenerated BSUID: the old
  # row's agreement must not pass to a stranger, so the BSUID gets its own
  # row, without the number, and the case is logged for a human to check.
  def self.lock_for_inbound!(phone_line:, bsuid:, phone:)
    bsuid = bsuid.to_s.strip.presence
    phone = PhonyRails.normalize_number(phone.to_s).presence if phone.present?
    raise ArgumentError, "a WhatsApp sender needs a BSUID or a phone" if bsuid.nil? && phone.nil?

    2.times do
      recipient = (bsuid && lock.find_by(phone_line:, bsuid:)) || (phone && lock.find_by(phone_line:, phone:))
      return recipient.adopt_identity!(bsuid:, phone:) if recipient

      insert({ phone_line_id: phone_line.id, bsuid:, phone: })
    end
    raise ActiveRecord::RecordNotFound, "WhatsApp recipient neither found nor inserted"
  end

  # Fills in the identifier this row was missing, when no other row holds it.
  def adopt_identity!(bsuid:, phone:)
    if bsuid && self.bsuid != bsuid
      return adopt_new_bsuid!(bsuid) if self.bsuid.present?

      self.bsuid = bsuid
    end
    self.phone = phone if phone && self.phone.nil? && !self.class.exists?(phone_line_id:, phone:)
    save! if changed?
    self
  end

  # A message from the person, sent at `at` (Meta's timestamp): it opens
  # the 24-hour window and is their agreement to hear from us on WhatsApp
  # when they had not given it. Only moves forward: a late retry of an old
  # message neither shortens the window, nor renames them, nor clears a
  # failure recorded since. Call on a locked row (lock_for_inbound!).
  def record_inbound!(at:, profile_name: nil)
    newest = last_inbound_at.nil? || at >= last_inbound_at
    self.last_inbound_at = at if newest
    self.profile_name = profile_name if newest && profile_name.present?
    self.attributes = { opted_in_at: at, opt_in_source: "message" } if opted_in_at.nil?
    self.unreachable_at = nil if unreachable_at && unreachable_at < at
    save! if changed?
    self
  end

  # They agreed, did not ask to stop, and the agreement has not lapsed.
  def opted_in?(now = Time.current)
    return false if opted_in_at.nil? || stopped_at.present?

    [ opted_in_at, last_inbound_at ].compact.max > now - AGREEMENT_LAPSES_AFTER
  end

  def stopped?
    stopped_at.present?
  end

  def window_open?(now = Time.current)
    last_inbound_at.present? && last_inbound_at > now - WINDOW
  end

  # Whether an agent's words may go to them on WhatsApp now, free: inside
  # the window, and not stopped, unless they wrote again since the stop
  # (replies are allowed then; reminders are not until it is unticked).
  def free_reply_possible?(now = Time.current)
    window_open?(now) && (stopped_at.nil? || last_inbound_at > stopped_at)
  end

  # The person a contact is on a line, when known: the one the contact
  # points at, else the one with the contact's number. Never looked up
  # without a number.
  def self.for_contact(contact, phone_line)
    return nil unless contact && phone_line

    linked = contact.whatsapp_recipient
    return linked if linked && linked.phone_line_id == phone_line.id
    return nil if contact.phone.blank?

    find_by(phone_line:, phone: contact.phone)
  end

  # The same, created from the contact's number when missing (an advisor
  # ticks a box for someone who never wrote), linked to the contact, and
  # row-locked until the end of the transaction.
  def self.lock_for_contact!(contact, phone_line)
    found = for_contact(contact, phone_line)
    recipient = found ? lock.find(found.id) : lock_for_inbound!(phone_line:, bsuid: nil, phone: contact.phone)
    contact.update_columns(whatsapp_recipient_id: recipient.id) if contact.whatsapp_recipient_id.nil?
    recipient
  end

  # « Ne plus écrire à cette personne sur WhatsApp », ticked by an agent:
  # holds for every team on the line. Unticked, it is cleared.
  def stop!(by:, at: Time.current)
    update!(stopped_at: at, stopped_by: by) unless stopped?
  end

  def unstop!
    update!(stopped_at: nil, stopped_by: nil) if stopped?
  end

  # « Accepte de recevoir nos messages sur WhatsApp », ticked by an advisor
  # with the person present. An agreement the person gave by writing first
  # stays theirs: the tick neither replaces nor clears it.
  def opt_in_at_desk!(by:, at: Time.current)
    return if opted_in_at.present?

    update!(opted_in_at: at, opt_in_source: "desk", opted_in_by: by)
  end

  def withdraw_desk_opt_in!
    update!(opted_in_at: nil, opt_in_source: nil, opted_in_by: nil) if opt_in_source == "desk"
  end

  def desk_opt_in?
    opt_in_source == "desk" && opted_in_at.present?
  end

  def unreachable?
    unreachable_at.present?
  end

  private

  def adopt_new_bsuid!(bsuid)
    Rails.logger.warn("WhatsApp recipient #{id}: their number now writes under another BSUID")
    Sentry.capture_message("WhatsApp number seen under a new BSUID", level: :warning,
      fingerprint: [ "whatsapp-number-new-bsuid" ], extra: { whatsapp_recipient_id: id })
    self.class.insert({ phone_line_id:, bsuid:, phone: nil })
    self.class.lock.find_by!(phone_line_id:, bsuid:)
  end

  def identified
    errors.add(:base, :blank) if bsuid.blank? && phone.blank?
  end
end
