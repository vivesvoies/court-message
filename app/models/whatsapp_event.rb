# A webhook from WhatsApp, as Meta sent it, saved before it is processed:
# if the save fails, Meta gets no 200 and tries again for 7 days; if
# processing fails or the app dies, the sweep finds it unprocessed. Kept 30
# days, so a new handler can be run over past events.
#
# `dedup_key` names what the webhook is about (a message's wamid, a status
# id): Meta may deliver the same webhook twice, and the second finds the key
# taken. Webhooks without one are kept each time; their processing is
# idempotent anyway.
# == Schema Information
#
# Table name: whatsapp_events
#
#  id           :bigint           not null, primary key
#  dedup_key    :string
#  error        :text
#  payload      :jsonb            not null
#  processed_at :datetime
#  received_at  :datetime         not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#
# Indexes
#
#  index_whatsapp_events_on_dedup_key  (dedup_key) UNIQUE WHERE (dedup_key IS NOT NULL)
#  index_whatsapp_events_unprocessed   (received_at) WHERE (processed_at IS NULL)
#
class WhatsappEvent < ApplicationRecord
  validates :payload, presence: true
  validates :received_at, presence: true

  scope :unprocessed, -> { where(processed_at: nil) }

  # Saves the payload once per key and returns the event, new or already
  # there. One statement, ON CONFLICT DO NOTHING: two deliveries of the same
  # webhook racing each other neither fail nor duplicate, and the caller's
  # transaction is not aborted by a unique violation.
  def self.record!(payload, dedup_key: nil, received_at: Time.current)
    return create!(payload:, received_at:) if dedup_key.blank?

    inserted = insert({ payload:, dedup_key:, received_at: }, unique_by: :index_whatsapp_events_on_dedup_key, returning: :id)
    inserted.any? ? find(inserted.first["id"]) : find_by!(dedup_key:)
  end

  def processed?
    processed_at.present?
  end
end
