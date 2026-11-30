module MessagesHelper
  # A small WhatsApp glyph: WhatsApp messages are told apart by it and by
  # their colour, never by the word. Labelled for screen readers.
  def whatsapp_logo(css_class: nil)
    tag.svg(class: [ "WhatsappLogo", css_class ], width: 13, height: 13, viewBox: "0 0 24 24", role: "img",
      aria: { label: "WhatsApp" }) do
      tag.path(fill: "#25a35a", d: "M12 2a10 10 0 0 0-8.6 15.1L2 22l5-1.3A10 10 0 1 0 12 2z") +
        tag.path(fill: "#fff", d: "M9 7.2c.3 0 .5 0 .7.5l.8 1.9c.1.3 0 .5-.2.7l-.6.7c.8 1.5 2 2.6 3.5 3.4l.7-.8c.2-.2.4-.3.7-.2" \
          "l1.9.9c.3.1.4.3.4.6 0 1.2-1 2.2-2.3 2.1C11 16.7 7.4 13 7.1 9.3 7 8 7.9 7.2 9 7.2z")
    end
  end

  # What the composer announces for a conversation's next message: the
  # route now, and, while a WhatsApp window is open, the route once it has
  # closed and when that is.
  def composer_routes(conversation, now: Time.current)
    routing = ChannelRouting.new(Message.new(conversation:), now:)
    route = routing.decide
    return [ route, nil, nil ] unless route.whatsapp?

    closes_at = routing.recipient.last_inbound_at + WhatsappRecipient::WINDOW
    [ route, ChannelRouting.new(Message.new(conversation:), now: closes_at + 1.second).decide, closes_at ]
  end

  def composer_state(route)
    route.blocked? ? "blocked" : route.channel
  end

  # The status shown under a message. A message still waiting for its
  # provider's confirmation is "on its way" for DELIVERY_CONFIRMATION_WINDOW,
  # then "not confirmed": it may still arrive, but agents should know.
  def message_status_label(message)
    return t("messages.status.read") if message.read_at && message.delivered_status?
    return t("messages.status.#{message.status}") unless message.delivery_pending?

    message.delivery_unconfirmed? ? t("messages.status.unconfirmed") : t("messages.status.submitted")
  end

  # When a WhatsApp send that lost its answer may be sent again by hand.
  def whatsapp_answer_lost_at(message)
    return nil unless message.whatsapp_channel? && message.unsent_status? && message.direction == :outbound

    at = message.provider_info&.dig("submission", "at")
    at && Time.zone.parse(at) + WhatsappProvider::ANSWER_LOST_AFTER
  end

  # A WhatsApp message Meta took but has not delivered (once unconfirmed),
  # or refused for a while: « Envoyer par SMS », unless our SMS don't reach
  # the person, nor for a file, which SMS can't carry.
  def whatsapp_sms_offer?(message)
    message.whatsapp_channel? && !message.media? && (message.submitted_status? || message.failed_status?) &&
      !message.conversation.contact.sms_refused?
  end

  # What the bubble says about its channel's story: SMS took over from
  # WhatsApp, and the WhatsApp copy arrived after all.
  def message_channel_note(message)
    info = message.provider_info || {}
    return t("messages.media_not_by_sms") if message.retryable? && info.dig("whatsapp_fallback", "no_sms")
    return nil unless message.sms_channel? && info["whatsapp_fallback"]

    arrived = info["whatsapp_arrived_at"] && Time.zone.parse(info["whatsapp_arrived_at"])
    return t("messages.arrived_too", time: "#{arrived.hour} h #{arrived.strftime('%M')}") if arrived
    return nil if info.dig("whatsapp_fallback", "reason") == "agent"

    t("messages.fell_back")
  end

  # Statuses that call for the agent's attention get a warning icon: not
  # delivered, or not confirmed.
  def message_status_warning?(message)
    message.retryable? || message.delivery_unconfirmed?
  end
end
