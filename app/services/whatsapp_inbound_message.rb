# One message a person sent to our number on WhatsApp (an item of a
# webhook's `messages`), taken to its conversation. Runs inside the item's
# transaction (WhatsappWebhook) and reports what happened:
#
# - :saved: in the contact's conversation (or « Expéditeurs inconnus »),
#   marked unread, broadcast as an SMS would be;
# - :duplicate: Meta sent this wamid before; nothing is created;
# - :ignored: from a person every team that knows them blocked;
# - :forwarded: nobody to receive it (a line without a reception team, a
#   sender without a number nobody knows), emailed to super admins;
# - :system: a notice from WhatsApp (number or BSUID changed), logged.
#
# The person's WhatsApp facts (WhatsappRecipient) are recorded first, under
# their row lock, whatever the outcome: their message opens the 24-hour
# window, and releases the agent's words held for them (WhatsappKnock).
# Nothing else is ever sent back.
#
# A photo, voice note or PDF: the bubble says what came (« Photo en cours de
# réception… »), the message is `media_pending` with Meta's media id in
# provider_info["media"], and WhatsappMediaFetchJob is asked, once the item
# is committed, to fetch the file. If the job never runs, the cron sweep
# (WhatsappMediaFetch.sweep!) fetches it.
class WhatsappInboundMessage
  # What the thread shows for each type, the text aside. The person's own
  # words (a caption, a button's label) come after it.
  PLACEHOLDERS = {
    "sticker" => "Message d’un type non pris en charge (autocollant).",
    "location" => "Message d’un type non pris en charge (position).",
    "contacts" => "Message d’un type non pris en charge (fiche contact).",
    "reaction" => "Message d’un type non pris en charge (réaction).",
    "order" => "Message d’un type non pris en charge (commande)."
  }.freeze
  UNSUPPORTED = "Message d’un type non pris en charge.".freeze
  # What was refused goes in the parenthesis: « Fichier non accepté (vidéo) ».
  def self.file_refused(what = nil)
    "Fichier non accepté#{" (#{what})" if what.present?}\u00a0: demandez un PDF ou une photo."
  end

  attr_reader :message, :outcome

  def initialize(line:, item:, contacts: nil)
    @line = line
    @item = item
    @profile = profile_for(Array(contacts))
  end

  def call
    wamid = @item["id"].to_s
    raise ArgumentError, "WhatsApp message without an id" if wamid.blank?
    return @outcome = system_notice if @item["type"] == "system"

    recipient = WhatsappRecipient.lock_for_inbound!(phone_line: @line, bsuid:, phone:)
    # Under the person's lock: a second delivery of this message, processed
    # at the same time, waits here and then finds the first one's row.
    return @outcome = :duplicate if Message.exists?(provider_message_id: wamid)

    recipient.record_inbound!(at: sent_at, profile_name: @profile&.dig("profile", "name"))
    # A tap on the knock, or any other message: the window is open, and the
    # words held for them leave held now, sent once this item is committed.
    WhatsappKnock.release!(recipient) if recipient.window_open?

    route = InboundRouting.new(from: phone, phone_line: @line, whatsapp_recipient: recipient).route
    @outcome = case route.outcome
    when :contact, :new_contact then save(route.contact, recipient, wamid)
    when :blocked then :ignored
    else forward(route.outcome)
    end
  end

  # What the bubble says.
  def content
    case type
    when "text" then @item.dig("text", "body").to_s.presence || UNSUPPORTED
    when "button" then @item.dig("button", "text").presence || UNSUPPORTED
    when "interactive" then interactive_reply_title || UNSUPPORTED
    when "image", "audio", "document" then WhatsappMedia.content(WhatsappMedia.label(type, media_status, **media_words), caption)
    when "video" then with_caption(self.class.file_refused("vidéo"))
    else PLACEHOLDERS.fetch(type, UNSUPPORTED)
    end
  end

  private

  def type = @item["type"].to_s

  def bsuid = @item["from_user_id"].presence || @profile&.dig("user_id").presence

  def phone = @item["from"].presence || @profile&.dig("wa_id").presence

  # Meta's time for the message, which may come late (a retry): the window
  # counts from it, not from our reception.
  def sent_at
    seconds = Integer(@item["timestamp"].to_s, exception: false)
    seconds ? Time.zone.at(seconds) : Time.current
  end

  # The entry of the webhook's `contacts` that describes this sender.
  def profile_for(contacts)
    contacts.find { |contact| contact.is_a?(Hash) && contact["user_id"].present? && contact["user_id"] == @item["from_user_id"] } ||
      contacts.find { |contact| contact.is_a?(Hash) && contact["wa_id"].present? && contact["wa_id"] == @item["from"] } ||
      (contacts.first if contacts.one? && contacts.first.is_a?(Hash))
  end

  def interactive_reply_title
    interactive = @item["interactive"] || {}
    (interactive["button_reply"] || interactive["list_reply"] || {})["title"].presence
  end

  def with_caption(text)
    WhatsappMedia.content(text, caption)
  end

  def caption = @item.dig(type, "caption").to_s.strip

  def media_words
    { voice: @item.dig("audio", "voice") != false, filename: (@item.dig("document", "filename").to_s.strip.presence if type == "document") }
  end

  # Photos and voice notes are fetched; a document only if the person's
  # phone calls it a PDF or a photo (the bytes decide after the fetch).
  # Any other file is refused at once.
  def media_status
    return nil unless %w[image audio document].include?(type)
    return "pending" unless type == "document"

    mime = @item.dig("document", "mime_type").to_s
    mime == "application/pdf" || WhatsappMedia::RECEIVED_TYPES[mime] == "image" ? "pending" : "refused"
  end

  def media_provider_info
    return {} unless media_status

    words = media_words
    { "media" => { "id" => @item.dig(type, "id").to_s.presence, "kind" => type, "caption" => caption.presence,
                   "filename" => words[:filename], "voice" => (false if type == "audio" && !words[:voice]),
                   "sha256" => @item.dig(type, "sha256").presence }.compact }
  end

  def save(contact, recipient, wamid)
    contact.save! if contact.new_record?
    # The first person a contact is linked to stays: a number now under
    # another BSUID is checked by a human (see WhatsappRecipient).
    contact.update_columns(whatsapp_recipient_id: recipient.id) if contact.whatsapp_recipient_id.nil?
    conversation = contact.find_or_create_conversation!
    answered = answered_message(conversation)
    @message = Message.create!(
      sender: contact, conversation:, content:, status: :inbound, channel: :whatsapp,
      phone_line: @line, provider_message_id: wamid, provider_info: provider_info.merge(button_info(answered)), media_status:,
      in_reply_to: answered
    )
    if @message.media_pending?
      id = @message.id
      # A nudge after the commit: the row is the truth, and the sweep fetches
      # what a job never got to.
      ActiveRecord.after_all_transactions_commit do
        WhatsappMediaFetchJob.perform_later(id)
      rescue StandardError => e
        # The message is saved: the sweep fetches its file within 10 minutes.
        Rails.logger.warn("WhatsApp media fetch not queued for message #{id}: #{e.class}")
      end
    end
    conversation.mark_as_unread!
    # Their message opens the window: the composer now says « WhatsApp ».
    conversation.broadcast_composer_channel
    :saved
  end

  # The message of ours the person answers (a tap on a reminder's button,
  # or a reply quoting it), by WhatsApp's context.id: the wamid of the
  # attempt it came from, which stays on the attempt after SMS took over.
  # Only in this conversation: a context.id never shows another
  # conversation's words.
  def answered_message(conversation)
    context_id = @item.dig("context", "id").to_s
    return nil if context_id.blank?

    message = MessageAttempt.find_by(provider_message_id: context_id)&.message || Message.find_by(provider_message_id: context_id)
    message if message && message.conversation_id == conversation.id && !message.inbound_status?
  end

  # Which button was tapped, by the modèle's stable id (`confirm`,
  # `decline`): a free message's reply carries it, a template's quick reply
  # carries its words.
  def button_info(answered)
    id = case type
    when "interactive" then @item.dig("interactive", "button_reply", "id").presence
    when "button" then answered&.team_template&.button_id_for(@item.dig("button", "payload"), @item.dig("button", "text"))
    end
    id ? { "button_id" => id.to_s.truncate(40) } : {}
  end

  # What support and later features need: Meta's time, the reminder a tap
  # answers (context.id) and its button's payload, the media id to fetch.
  def provider_info
    { "channel" => "whatsapp", "timestamp" => sent_at.iso8601, "type" => type,
      "message" => @item.except("text") }.merge(media_provider_info)
  end

  # Sent inside the item's transaction: if it fails, the item fails and the
  # sweep tries again, rather than losing the message.
  def forward(reason)
    SystemMessagesMailer.inbound(
      sender: phone ? PhonyRails.normalize_number(phone) : (@profile&.dig("profile", "name") || bsuid).to_s,
      text: forwarded_text, reason:, line_phone: @line.phone, received_at: sent_at.iso8601, channel: "whatsapp"
    ).deliver_now
    :forwarded
  end

  # A file is not fetched for a message no team receives: the email says
  # so, with Meta's id, which support can still fetch for 7 days.
  def forwarded_text
    return content unless media_status == "pending"

    "Fichier reçu (#{type}), non récupéré : aucune équipe ne reçoit ce message. " \
      "Identifiant Meta #{@item.dig(type, 'id')}, valable 7 jours.#{" Légende : « #{caption} »" if caption.present?}"
  end

  # A number or BSUID change. Never applied by itself (a number may now be
  # someone else's): logged for a human, the raw event kept.
  def system_notice
    Rails.logger.warn("WhatsApp system notice #{@item.dig('system', 'type').inspect} on line #{@line.id}")
    Sentry.capture_message("WhatsApp system notice", level: :warning,
      fingerprint: [ "whatsapp-system-notice" ], extra: { system_type: @item.dig("system", "type"), phone_line_id: @line.id })
    :system
  end
end
