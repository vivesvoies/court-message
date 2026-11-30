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
#  id            :bigint           not null, primary key
#  dedup_key     :string
#  error         :text
#  handled_items :jsonb            not null
#  payload       :jsonb            not null
#  processed_at  :datetime
#  received_at   :datetime         not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#
# Indexes
#
#  index_whatsapp_events_on_dedup_key    (dedup_key) UNIQUE WHERE (dedup_key IS NOT NULL)
#  index_whatsapp_events_on_received_at  (received_at)
#  index_whatsapp_events_unprocessed     (received_at) WHERE (processed_at IS NULL)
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

  # The request processes its event at once: the sweep leaves it this long,
  # so that it does not race a request still at work.
  SWEEP_AFTER = 1.minute

  # The sweep: every event the request left unprocessed (the app died, an
  # item failed), oldest first. An item that fails again stays recorded on
  # its event, and the health check reports it.
  def self.process_pending!(now: Time.current)
    ids = unprocessed.where(received_at: ..now - SWEEP_AFTER).order(:received_at).pluck(:id)
    processed = ids.count do |id|
      WhatsappWebhook.process(id)
    rescue StandardError => e
      WhatsappWebhook.report_quietly(e, whatsapp_event_id: id)
      false
    end
    { processed:, left: ids.size - processed }
  end

  # Meta keeps messages 30 days; so do we, for replays and support. An
  # unprocessed event is kept until it is processed: it may be the only
  # copy of a message.
  KEPT_FOR = 30.days

  def self.purge!(now: Time.current)
    where(received_at: ...now - KEPT_FOR).where.not(processed_at: nil).delete_all
  end

  def processed?
    processed_at.present?
  end
end
