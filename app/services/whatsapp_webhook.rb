# Processes a saved WhatsApp webhook (WhatsappEvent): each message and each
# status it carries, in its own transaction, database work only (no call to
# Meta). Called by the webhook request right after the save, and by the
# sweep (`rake whatsapp:process_events`) for whatever the request left.
#
# - The event is claimed FOR UPDATE SKIP LOCKED: the request and the sweep
#   never work on it together, and a processed event is left alone.
# - Every handler is idempotent (the wamid is unique on messages, statuses
#   rank, timestamps only move forward), so an event read again after a
#   crash between two items finds the first one done.
# - An item that fails is rolled back alone and named in the event's error;
#   the event stays unprocessed, so the sweep tries it again and the health
#   check reports it after 10 minutes. The other items are kept.
# - A line we don't know (its phone_number_id is on no PhoneLine) is never
#   guessed: its items fail that way until the line is set up in Avo.
class WhatsappWebhook
  class UnknownLine < StandardError; end

  def self.process(event_id)
    new(event_id).process
  end

  def initialize(event_id)
    @event_id = event_id
  end

  # True when the event was processed now, false when another process holds
  # it, it was already processed, or an item failed.
  def process
    WhatsappEvent.transaction do
      event = WhatsappEvent.unprocessed.lock("FOR UPDATE SKIP LOCKED").find_by(id: @event_id)
      event ? process_items(event) : false
    end
  end

  private

  def process_items(event)
    errors = items(event.payload).each_with_index.filter_map do |(kind, value, item), index|
      WhatsappEvent.transaction(requires_new: true) { handle(kind, value, item) }
      nil
    rescue StandardError => e
      report(e, event, index, kind)
      "item #{index} (#{kind}): #{e.class}: #{e.message.to_s.truncate(200)}"
    end

    if errors.empty?
      event.update!(processed_at: Time.current, error: nil)
      true
    else
      event.update!(error: errors.join("\n"))
      false
    end
  end

  # [kind, change value, item] for each message and status of the payload.
  # Other fields (template and account updates) are not handled yet: they
  # stay in whatsapp_events, logged by type.
  def items(payload)
    Array(payload["entry"]).flat_map do |entry|
      Array(entry.is_a?(Hash) ? entry["changes"] : nil).flat_map do |change|
        next [] unless change.is_a?(Hash)
        next skip(change["field"]) unless change["field"] == "messages" && change["value"].is_a?(Hash)

        value = change["value"]
        report_errors(value)
        Array(value["messages"]).map { |item| [ :message, value, item ] } +
          Array(value["statuses"]).map { |item| [ :status, value, item ] }
      end
    end
  end

  def handle(kind, value, item)
    line = line_for(value)
    case kind
    when :message then WhatsappInboundMessage.new(line:, item:, contacts: value["contacts"]).call
    when :status then WhatsappStatusUpdate.new(line:, item:).call
    end
  end

  def line_for(value)
    phone_number_id = value.dig("metadata", "phone_number_id")
    PhoneLine.for_whatsapp(phone_number_id) || raise(UnknownLine, "no line has phone_number_id #{phone_number_id.inspect}")
  end

  def skip(field)
    Rails.logger.info("WhatsApp webhook field #{field.inspect} not handled")
    []
  end

  # Errors Meta attaches to the change itself (not to a message or status).
  def report_errors(value)
    codes = Array(value["errors"]).filter_map { |error| error["code"] if error.is_a?(Hash) }
    return if codes.empty?

    Rails.logger.warn("WhatsApp webhook errors: #{codes.join(', ')}")
    Sentry.capture_message("WhatsApp webhook carries errors", level: :warning,
      fingerprint: [ "whatsapp-webhook-errors" ], extra: { codes: })
  end

  def report(error, event, index, kind)
    Rails.logger.error("WhatsApp event #{event.id}, item #{index} (#{kind}) failed: #{error.class}")
    if error.is_a?(UnknownLine)
      Sentry.capture_message("WhatsApp webhook for a line we don't know", level: :error,
        fingerprint: [ "whatsapp-webhook-unknown-line" ], extra: { whatsapp_event_id: event.id, error: error.message })
    else
      Sentry.capture_exception(error, extra: { whatsapp_event_id: event.id, item: index })
    end
  end
end
