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
