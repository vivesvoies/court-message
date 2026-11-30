# Processes a saved WhatsApp webhook (WhatsappEvent): each message and each
# status it carries, in its own transaction, database work only (no call to
# Meta). Called by the webhook request right after the save, and by the
# sweep (`rake whatsapp:process_events`) for whatever the request left.
#
# - The event is claimed with a session advisory lock, taken without
#   waiting: the request and the sweep never work on it together, and a
#   processed event is left alone.
# - Each item's transaction also records the item on the event
#   (handled_items): an event read again after a crash, or because another
#   item failed, skips what is done. Handlers are idempotent besides (the
#   wamid is unique on messages, statuses rank, timestamps only move
#   forward), for a crash between an item's work and its commit.
# - An item that fails is rolled back alone and named in the event's error;
#   the event stays unprocessed, so the sweep tries it again and the health
#   check reports it after 10 minutes. The other items are kept.
# - A line we don't know (its phone_number_id is on no PhoneLine) is never
#   guessed: its items fail that way until the line is set up in Avo.
#
# Errors reach Sentry by class and backtrace only: their messages can hold
# a number (a unique violation's DETAIL), and webhooks hold people's words.
class WhatsappWebhook
  class UnknownLine < StandardError; end

  def self.process(event_id)
    new(event_id).process
  end

  def initialize(event_id)
    @event_id = event_id
  end

  # Namespace of the advisory locks, beside the event's id.
  LOCK_NAMESPACE = 7_401

  # True when the event was processed now, false when another process holds
  # it, it was already processed, or an item failed.
  def process
    return false unless WhatsappEvent.unprocessed.exists?(id: @event_id)
    return false unless lock

    begin
      event = WhatsappEvent.unprocessed.find_by(id: @event_id)
      event ? process_items(event) : false
    ensure
      unlock
    end
  end

  private

  def lock
    advisory("pg_try_advisory_lock")
  end

  def unlock
    advisory("pg_advisory_unlock")
  end

  # Session-level: held across the items' transactions, released at the end.
  def advisory(function)
    WhatsappEvent.connection.select_value(
      WhatsappEvent.sanitize_sql_array([ "SELECT #{function}(?, ?)", LOCK_NAMESPACE, Integer(@event_id) & 0x7fffffff ])
    )
  end

  def process_items(event)
    handled = event.handled_items.to_set
    errors = items(event.payload).each_with_index.filter_map do |(kind, value, item), index|
      key = item_key(kind, item, index)
      next if handled.include?(key)

      WhatsappEvent.transaction(requires_new: true) do
        handle(kind, value, item)
        WhatsappEvent.where(id: event.id).update_all([ "handled_items = handled_items || ?::jsonb", [ key ].to_json ])
      end
      handled << key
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

  # What names an item across deliveries of its event.
  def item_key(kind, item, index)
    return "#{kind}:#{index}" unless item.is_a?(Hash) && item["id"].present?

    kind == :status ? "status:#{item['id']}:#{item['status']}:#{item['timestamp']}" : "message:#{item['id']}"
  end

  # Fields about a template: its status (approved, paused, rejected…) and
  # its category, from the account (the entry's id).
  TEMPLATE_FIELDS = %w[message_template_status_update template_category_update].freeze

  # [kind, change value, item] for each message and status of the payload,
  # and for each change to a template. Other fields (account updates) are
  # not handled yet: they stay in whatsapp_events, logged by type.
  def items(payload)
    Array(payload["entry"]).flat_map do |entry|
      Array(entry.is_a?(Hash) ? entry["changes"] : nil).flat_map do |change|
        next [] unless change.is_a?(Hash)
        if TEMPLATE_FIELDS.include?(change["field"]) && change["value"].is_a?(Hash)
          next [ [ :template, { "field" => change["field"], "account_id" => entry["id"].to_s }, change["value"] ] ]
        end
        next skip(change["field"]) unless change["field"] == "messages" && change["value"].is_a?(Hash)

        value = change["value"]
        report_errors(value)
        Array(value["messages"]).map { |item| [ :message, value, item ] } +
          Array(value["statuses"]).map { |item| [ :status, value, item ] }
      end
    end
  end

  def handle(kind, value, item)
    return WhatsappTemplateStatus.from_webhook(value["field"], value["account_id"], item) if kind == :template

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
      self.class.report_quietly(error, whatsapp_event_id: event.id, item: index)
    end
  end

  # An exception to Sentry without its message, which may quote a number.
  def self.report_quietly(error, **extra)
    Sentry.capture_message("WhatsApp processing failed: #{error.class}", level: :error,
      fingerprint: [ "whatsapp-processing-failed", error.class.name ],
      extra: extra.merge(backtrace: Array(error.backtrace).first(15)))
  end
end
