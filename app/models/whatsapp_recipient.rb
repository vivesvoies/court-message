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

  def unreachable?
    unreachable_at.present?
  end

  private

  def identified
    errors.add(:base, :blank) if bsuid.blank? && phone.blank?
  end
end
