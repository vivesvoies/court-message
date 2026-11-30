module ConversationsHelper
  def current_conversation?(conversation)
    params[:selected] == conversation.id.to_s or @conversation == conversation
  end

  def last_message_extract_for(conversation)
    content = conversation.last_message&.content || ""
    (content.length > 113) ? "#{content[0...110]}..." : content
  end

  # « À répondre avant 14 h 05 », « À répondre avant demain 10 h 12 »:
  # the end of the free WhatsApp window, while the person's message is the
  # last word. Hidden by the page when the time passes (expiry controller).
  def whatsapp_reply_cue_for(conversation, now: Time.current)
    ends_at = conversation.last_message&.whatsapp_reply_before(now)
    return nil unless ends_at

    ends_at = ends_at.in_time_zone
    time = "#{ends_at.hour} h #{ends_at.strftime('%M')}"
    day = ends_at.to_date == now.in_time_zone.to_date ? time : t("conversations.conversation.tomorrow_at", time:)
    tag.div(t("conversations.conversation.reply_before", time: day), class: "Conversation__cue",
      data: { controller: "expiry", expiry_at_value: ends_at.iso8601 })
  end

  # Descriptive notes under the conversation's title: what is known about
  # reaching the person, never an order. « Nos SMS n’arrivent pas chez cette
  # personne », « WhatsApp accepté au guichet le 30 novembre »…
  def contact_reach_notes(conversation)
    contact = conversation.contact
    notes = []
    notes << t("conversations.reach.sms_refused") if contact.sms_refused?

    recipient = WhatsappRecipient.for_contact(contact, PhoneLine.with_whatsapp_for(conversation.team))
    if recipient&.stopped?
      notes << t("conversations.reach.stopped")
    elsif recipient&.unreachable?
      notes << t("conversations.reach.unreachable")
    elsif recipient&.desk_opt_in?
      notes << t("conversations.reach.desk_opt_in", date: l(recipient.opted_in_at.to_date, format: "%-d %B"))
    end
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
