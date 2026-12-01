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

  # GSM 03.38: one character outside it sends the whole text as UCS-2.
  GSM_BASIC = ("@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡" \
    "ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà").chars.to_set.freeze
  GSM_EXTENDED = "^{}\\[~]|€".chars.to_set.freeze

  # How many SMS a text takes, as the network bills it (what sms-length
  # counts in the browser for free text).
  def sms_count(text)
    chars = text.to_s.chars
    if chars.all? { |char| GSM_BASIC.include?(char) || GSM_EXTENDED.include?(char) }
      length = chars.sum { |char| GSM_EXTENDED.include?(char) ? 2 : 1 }
      length <= 160 ? 1 : (length / 153.0).ceil
    else
      length = text.to_s.encode("UTF-16LE").bytesize / 2
      length <= 70 ? 1 : (length / 67.0).ceil
    end
  end

  # The knock free text may wait behind (« par WhatsApp »), when the
  # window is closed and the person can get one, else nil.
  def composer_knock(conversation, route)
    return nil if route.whatsapp?

    routing = ChannelRouting.new(Message.new(conversation:))
    routing.knock_template if routing.knock_available?
  end

  # Whether the composer opens on the team's modèles and the ways to send
  # free text: the WhatsApp window is closed and we start with this person
  # on WhatsApp, so a reminder, or free words behind a knock, is what can
  # reach them there.
  def composer_opens_on_modeles?(conversation, route, team_templates, knock: nil)
    return false if route.whatsapp?
    return true if knock
    return false if team_templates.none?(&:reminder?)

    ChannelRouting.new(Message.new(conversation:)).starts_on_whatsapp?
  end

  SHORT_DAYS = %w[dim. lun. mar. mer. jeu. ven. sam.].freeze
  SHORT_MONTHS = %w[janv. févr. mars avr. mai juin juil. août sept. oct. nov. déc.].freeze

  # The dates a reminder's form offers in one click: today, tomorrow, and
  # the next working days (« mer. 2 déc. »), Sundays left out.
  def reminder_date_chips(today: Time.zone.today, count: 6)
    dates = (0..10).map { |offset| today + offset }.reject { |date| date.sunday? && date != today }.first(count)
    dates.map do |date|
      label = if date == today then t("messages.reminder.today")
      elsif date == today + 1 then t("messages.reminder.tomorrow")
      else "#{SHORT_DAYS[date.wday]} #{date.day} #{SHORT_MONTHS[date.month - 1]}"
      end
      [ date, label ]
    end
  end

  def composer_state(route)
    route.blocked? ? "blocked" : route.channel
  end

  # The status shown under a message. A message still waiting for its
  # provider's confirmation is "on its way" for DELIVERY_CONFIRMATION_WINDOW,
  # then "not confirmed": it may still arrive, but agents should know.
  def message_status_label(message)
    return held_status_label(message) if message.held?
    return t("messages.status.read") if message.read_at && message.delivered_status?
    return t("messages.status.#{message.status}") unless message.delivery_pending?

    message.delivery_unconfirmed? ? t("messages.status.unconfirmed") : t("messages.status.submitted")
  end

  # A held message waits for the person to tap its knock's button, then,
  # after a day, says they have not.
  def held_status_label(message)
    return t("messages.status.untapped") if message.knock_untapped?

    t("messages.status.held", button: message.knock_info["button"] || WhatsappKnock::TEMPLATES.values.first)
  end

  # When the status shown changes by itself on a page left open, and to
  # what: « Envoi non confirmé » for a send WhatsApp or the network has not
  # confirmed, « Pas encore lu » for a knock nobody tapped. Nil when it
  # won't change by itself.
  def message_status_switch(message, now: Time.current)
    if message.held?
      at = message.knock_untapped_at
      return at && at > now ? [ at, t("messages.status.untapped") ] : nil
    end
    return nil unless message.delivery_pending? && !message.delivery_unconfirmed?(now)

    [ message.delivery_unconfirmed_at, t("messages.status.unconfirmed") ]
  end

  # A held message nobody tapped for a day: « Envoyer par SMS », the agent's
  # choice, unless our SMS don't reach the person.
  def held_sms_offer?(message)
    message.held? && message.knock_attempt_id.present? && !message.conversation.contact.sms_refused?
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
    return t("messages.reminder_too_late") if message.reminder_overtaken?
    return nil unless message.sms_channel? && info["whatsapp_fallback"]

    arrived = info["whatsapp_arrived_at"] && Time.zone.parse(info["whatsapp_arrived_at"])
    return t("messages.arrived_too", time: "#{arrived.hour} h #{arrived.strftime('%M')}") if arrived
    return nil if info.dig("whatsapp_fallback", "reason") == "agent"

    t("messages.fell_back")
  end

  # Statuses that call for the agent's attention get a warning icon: not
  # delivered, or not confirmed.
  def message_status_warning?(message)
    return message.knock_untapped? if message.held?

    message.retryable? || message.reminder_overtaken? || message.delivery_unconfirmed?
  end
end
