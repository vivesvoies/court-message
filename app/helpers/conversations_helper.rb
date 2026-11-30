module ConversationsHelper
  def current_conversation?(conversation)
    params[:selected] == conversation.id.to_s or @conversation == conversation
  end

  def last_message_extract_for(conversation)
    content = conversation.last_message&.content || ""
    (content.length > 113) ? "#{content[0...110]}..." : content
  end

  # « Fenêtre de discussion ouverte jusqu’à aujourd’hui à 16 h », « … demain
  # à 16 h 30 »: the end of the free WhatsApp window, while the person's
  # message is the last word. Hidden by the page when the time passes
  # (expiry controller).
  def whatsapp_reply_cue_for(conversation, now: Time.current)
    ends_at = conversation.last_message&.whatsapp_reply_before(now)
    return nil unless ends_at

    ends_at = ends_at.in_time_zone
    tag.div(t("conversations.conversation.window_open", when: window_end_words(ends_at, now)), class: "Conversation__cue",
      data: { controller: "expiry", expiry_at_value: ends_at.iso8601 })
  end

  # « aujourd’hui à 16 h », « demain à 16 h 30 », « lundi 7 décembre à 9 h »,
  # in Europe/Paris, with narrow no-break spaces around « h ».
  def window_end_words(time, now = Time.current)
    time = time.in_time_zone
    hour = time.min.zero? ? "#{time.hour}\u202fh" : "#{time.hour}\u202fh\u202f#{time.strftime('%M')}"
    days = (time.to_date - now.in_time_zone.to_date).to_i
    case days
    when 0 then t("conversations.conversation.today_at", time: hour)
    when 1 then t("conversations.conversation.tomorrow_at", time: hour)
    else t("conversations.conversation.day_at", day: l(time.to_date, format: "%A %-d %B"), time: hour)
    end
  end

  # Descriptive notes under the conversation's title: what is known about
  # reaching the person, never an order. « Canal privilégié : WhatsApp »,
  # « … : SMS (par défaut) » (where the team's line has WhatsApp), « Pas de WhatsApp sur ce numéro
  # pour l’instant », « Nos SMS n’arrivent pas chez cette personne ».
  def contact_reach_notes(conversation)
    contact = conversation.contact
    notes = []
    line = PhoneLine.with_whatsapp_for(conversation.team)
    if line && !contact.unidentified?
      key = contact.preferred_channel ? "channel" : "default_channel"
      channel = contact.preferred_channel || conversation.team.default_channel
      notes << t("conversations.reach.#{key}", channel: t("contacts.channel.#{channel}"))
      notes << t("conversations.reach.unreachable") if WhatsappRecipient.for_contact(contact, line)&.unreachable?
    end
    notes << t("conversations.reach.sms_refused") if contact.sms_refused?
    notes
  end

  def last_message_class_for(conversation)
    direction = conversation.last_message&.direction
    direction ? "Conversation__sub--#{direction}" : "Conversation__sub--empty"
  end

  def link_to_or_create_conversation(contact, team)
    if contact.conversation.present?
      link_to contact.name, team_conversation_path(team, contact.conversation.id), class: "ContactSearchResult__action", data: { turbo_frame: :primary, turbo_action: :advance }
    else
      button_to contact.name, team_conversations_path(@team, contact: contact.id),
          method: :post,
          data: { turbo_frame: :primary },
          class: "ContactSearchResult__action"
    end
  end
end
