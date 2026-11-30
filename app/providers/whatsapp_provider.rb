# Sends a message on WhatsApp. `submit` is the only method that calls
# Meta's messages endpoint (a test fails if another caller of
# WhatsappClient#send_message appears): the walls against sending twice
# and against spending live here, and nowhere else. Three steps, and no
# lock held across the HTTP call:
#
# 1. One short transaction. Lock the person (WhatsappRecipient) and check
#    they may be written to; lock the message and stop if it already has a
#    pending attempt (the database also allows only one); for a paid send,
#    check the kill switch and the cap per person, and reserve the price on
#    the line's month (WhatsappSpend, locked). Insert the attempt,
#    `pending`, with our reference. Commit.
# 2. Call Meta, with that reference as biz_opaque_callback_data. A file
#    (photo, PDF) is first uploaded to Meta's media endpoint, which sends
#    nothing to anyone: an upload that fails ends the attempt as « Message
#    non distribué », and « Réessayer » uploads again.
# 3. Record Meta's answer on the attempt and the message, and decide in the
#    same transaction what follows a refusal (MetaErrors): SMS takes over,
#    or « Message non distribué » with « Réessayer ».
#
# A reminder that opens the conversation goes as its Meta template
# (`template`, paid): it also meets the template's own walls (approved and
# utility, enough time left before the appointment, read when it leaves),
# its attempt keeps when it stops being worth delivering (`expires_at`,
# WhatsappReminderExpiry), and any refusal hands it to SMS at once: a
# reminder can't wait for an agent's « Réessayer ». Inside the window it
# goes free, with its reply buttons (`interactive`).
#
# A held message (WhatsappKnock) goes as its knock (`knock`, paid, a
# template asking the person to tap « Lire la réponse »), never as text
# until the person's message releases it. A knock already waiting for the
# person is not sent again: the message joins it. Any refusal of the knock
# hands every message held behind it to SMS at once.
#
# What can go wrong, and what then:
# - two clicks, two agents, a job run again: the second finds the pending
#   attempt (or hits the unique index) and sends nothing;
# - a crash after step 1, a timeout, or an answer we can't read: the
#   attempt stays pending and the message unsent. Nothing automatic sends
#   it again. Meta's `sent` webhook adopts it by our reference
#   (WhatsappStatusUpdate); otherwise it is flagged after 10 minutes and
#   only an agent's « Réessayer » sends again, under « Ce message est
#   peut-être déjà parti. »;
# - the contact switched to « SMS » while a paid send leaves: the choice
#   is read once, just before the attempt is created. A change committed
#   before that read wins; one committed after lets this message go;
# - a late or repeated answer: statuses rank on the attempt
#   (WhatsappStatusUpdate), and step 3 never moves a message backwards.
#
# Locks are taken in one order everywhere WhatsApp touches them: attempt,
# then person, then message (step 1 has no attempt yet). A webhook for the
# same message can then wait, never deadlock.
class WhatsappProvider
  # Kinds Meta bills: they go through the budget, the cap and the kill
  # switch. Free replies inside the window don't.
  PAID_KINDS = %w[template knock].freeze
  # The loop guard Meta doesn't have.
  PAID_SENDS_PER_PERSON_PER_DAY = 3
  # Meta answers within seconds: an attempt still pending after this lost
  # its answer.
  ANSWER_LOST_AFTER = 10.minutes

  # outcome:
  # - :accepted: Meta took it;
  # - :pending: nothing done, an attempt is already out (or another
  #   request is sending it), or the message waits for its knock's tap;
  # - :held: a knock already waits for the person: the message joined it,
  #   nothing was sent;
  # - :walled: nothing sent, a wall said no (`reason`); the message goes
  #   by SMS instead (`fallback`);
  # - :refused: Meta said no (`error_kind`), or the request never reached
  #   it; `fallback` says whether SMS took over;
  # - :undetermined: the answer was lost; the attempt stays pending.
  Result = Struct.new(:outcome, :attempt, :reason, :error_kind, :fallback, keyword_init: true) do
    def sent_or_may_have? = %i[accepted undetermined].include?(outcome)
  end

  def initialize(client: WhatsappClient.new)
    @client = client
  end

  def submit(message, kind: nil)
    kind = (kind || default_kind(message)).to_s
    raise ArgumentError, "unknown WhatsApp kind #{kind}" unless MessageAttempt::KINDS.include?(kind)

    # Writing first to a person who never wrote to us: they get their row on
    # the line now, where WhatsApp's verdict on their number (131026) and
    # their window will be kept.
    meet_recipient(message) if PAID_KINDS.include?(kind)

    # Built first: a message we can't put into words for Meta fails here,
    # before anything is reserved.
    reference = SecureRandom.uuid
    body = payload(message, kind, reference)

    attempt = reserve(message, kind, reference)
    return attempt if attempt.is_a?(Result)

    if kind == "media"
      upload = upload(message)
      return record(message, attempt, upload) unless upload.accepted?

      body[body[:type].to_sym][:id] = upload.media_id
    end

    answer = @client.send_message(phone_number_id: message.phone_line.whatsapp_phone_number_id, payload: body)
    record(message, attempt, answer)
  end

  # Messages whose WhatsApp send lost its answer: unsent, their attempt
  # still pending past ANSWER_LOST_AFTER. They may have gone out.
  def self.answer_lost?(message, now = Time.current)
    return false unless message.whatsapp_channel? && message.unsent_status?

    at = message.provider_info&.dig("submission", "at")
    at.present? && Time.zone.parse(at) <= now - ANSWER_LOST_AFTER
  end

  private

  # Step 1. Returns the pending attempt, or a Result when nothing may go.
  def reserve(message, kind, reference)
    walled = nil
    attempt = Message.transaction do
      recipient = recipient_for(message)
      recipient&.lock!
      message.lock!("FOR NO KEY UPDATE")

      next Result.new(outcome: :pending) unless message.whatsapp_channel? && message.unsent_status?
      next Result.new(outcome: :pending) if message.attempts.pending.exists?
      # A held message's words wait for the tap; only a held message knocks.
      next Result.new(outcome: :pending) if message.held? != (kind == "knock")

      # One waiting knock per person, read under their lock: a second held
      # message waits with the first, and is released with it.
      if kind == "knock" && recipient && (waiting = WhatsappKnock.waiting_attempt(recipient, except: message))
        WhatsappKnock.behind!(message, waiting)
        next Result.new(outcome: :held, attempt: waiting)
      end

      walled = wall(message, recipient, kind)
      # Reserved only once every other wall let it through: a refused send
      # must not spend the budget.
      if walled.nil? && PAID_KINDS.include?(kind) && !WhatsappSpend.lock_for!(message.phone_line).reserve!
        walled = :budget
      end
      next if walled

      price = WhatsappSpend::PAID_SEND_CENTS if PAID_KINDS.include?(kind)
      # A reminder's time-to-live, from its appointment, counted from now:
      # the cron hands it to SMS if WhatsApp has not delivered it by then.
      expires_at = Time.current + ChannelRouting.reminder_ttl(message.event_at) if kind == "template" && message.event_at
      attempt = message.attempts.create!(channel: "whatsapp", kind:, reference:, status: "pending", price_cents: price, expires_at:)
      # The knock is not the message: its clock and its id stay on the
      # attempt, and the bubble says « En attente ».
      if kind == "knock"
        WhatsappKnock.behind!(message, attempt)
        next attempt
      end

      # The message's clock (« Envoi en cours… », the lost-answer flag)
      # starts with this attempt, and its current WhatsApp id is this one's.
      message.update!(provider_message_id: nil, provider_info: (message.provider_info || {}).merge(
        "submission" => { "reference" => attempt.reference, "at" => attempt.created_at.utc.iso8601 }
      ))
      attempt
    end
    walled ? fall_back(message, nil, :walled, walled) : attempt
  rescue ActiveRecord::RecordNotUnique
    # Another request inserted its pending attempt between our check and
    # our insert: it is the one sending.
    Result.new(outcome: :pending)
  end

  # One insert that does nothing when the row exists (two sends at once
  # make one row). The contact points at it unless it points elsewhere.
  def meet_recipient(message)
    contact = message.conversation.contact
    line = message.phone_line
    return if line.nil? || contact.phone.blank? || WhatsappRecipient.for_contact(contact, line)

    WhatsappRecipient.insert({ phone_line_id: line.id, phone: contact.phone },
      unique_by: :index_whatsapp_recipients_on_phone_line_id_and_phone)
    recipient = WhatsappRecipient.find_by!(phone_line: line, phone: contact.phone)
    Contact.where(id: contact.id, whatsapp_recipient_id: nil).update_all(whatsapp_recipient_id: recipient.id)
    contact.reload
  end

  def recipient_for(message)
    WhatsappRecipient.for_contact(message.conversation.contact, message.phone_line)
  end

  # Why this message may not go on WhatsApp now, if it may not.
  def wall(message, recipient, kind)
    line = message.phone_line
    return :line unless line&.whatsapp_usable?
    return :no_recipient unless recipient && address(message, recipient)

    if PAID_KINDS.include?(kind)
      # We never start on WhatsApp with a person whose channel is SMS. Read
      # from the database: `message.lock!` reloaded the message, so its
      # conversation and contact are loaded afresh.
      return :sms_preferred unless message.conversation.contact.channel == "whatsapp"
      return :paid_sends_off if WhatsappSpend.paid_sends_off?
      return :template_unusable if %w[template knock].include?(kind) && !message.whatsapp_template&.usable?
      return :too_late if kind == "template" && !time_left?(message)
      return :person_cap if paid_sends_today(recipient) >= PAID_SENDS_PER_PERSON_PER_DAY
    else
      return :window_closed unless recipient.window_open?
    end
    nil
  end

  # A reminder that leaves now still has time to be delivered before its
  # appointment (ChannelRouting.reminder_ttl), read when it actually
  # leaves: a « Réessayer » an hour later counts from then.
  def time_left?(message)
    return true unless message.event_at

    ChannelRouting.reminder_time_left?(ChannelRouting.reminder_ttl(message.event_at),
      sms_refused: message.conversation.contact.sms_refused?)
  end

  # What a message goes as when the caller does not say: its file, its
  # knock (held), its template (a reminder that opens the conversation),
  # its reply buttons (a reminder inside the window), or its words. A
  # message once held keeps its knock's template on its row, and goes as
  # text once released.
  def default_kind(message)
    if message.media? then "media"
    elsif message.held? then "knock"
    elsif message.whatsapp_template_id && message.knock_info.empty? then "template"
    elsif message.team_template&.reply_buttons.present? then "interactive"
    else "text"
    end
  end

  # Paid sends to the person (any team, this line) in the last 24 hours.
  # Read under the person's lock: two sends can't both see 2.
  def paid_sends_today(recipient)
    MessageAttempt.joins(message: { conversation: :contact })
      .where(contacts: { whatsapp_recipient_id: recipient.id }, kind: PAID_KINDS)
      .where.not(status: "refused").where(created_at: 24.hours.ago..).count
  end

  def address(message, recipient)
    (recipient.phone.presence || message.conversation.contact.phone.presence)&.delete_prefix("+")
  end

  def payload(message, kind, reference)
    recipient = recipient_for(message)
    base = { recipient_type: "individual", to: recipient && address(message, recipient), biz_opaque_callback_data: reference }
    case kind
    when "text" then base.merge(type: "text", text: { body: message.content, preview_url: false })
    when "template" then base.merge(type: "template", template: template(message))
    when "knock" then base.merge(type: "template", template: knock(message))
    when "interactive" then base.merge(type: "interactive", interactive: interactive(message))
    when "media" then base.merge(media_payload(message))
    else raise NotImplementedError, "WhatsApp #{kind} messages are not sent yet"
    end
  end

  # An image or a document, its id filled in once uploaded. The agent's
  # words go as the caption.
  def media_payload(message)
    blob = message.media.blob || raise(ArgumentError, "message #{message.id} has no file")
    caption = message.media_info["caption"].presence
    if WhatsappMedia::SENT_TYPES[blob.content_type] == "image"
      { type: "image", image: { caption: }.compact }
    elsif WhatsappMedia::SENT_TYPES[blob.content_type] == "document"
      { type: "document", document: { filename: blob.filename.sanitized, caption: }.compact }
    else
      raise ArgumentError, "message #{message.id} has a file WhatsApp can't send"
    end
  end

  # The file, handed to Meta. Whatever goes wrong, nothing reached the
  # person: a lost answer counts as never sent.
  def upload(message)
    blob = message.media.blob
    answer = blob.open do |file|
      @client.upload_media(phone_number_id: message.phone_line.whatsapp_phone_number_id, io: file,
        content_type: blob.content_type, filename: blob.filename.sanitized)
    end
    answer.undetermined? ? WhatsappClient::Answer.new(outcome: :not_sent, error_title: answer.error_title) : answer
  rescue StandardError => e
    WhatsappClient::Answer.new(outcome: :not_sent, error_title: "media upload: #{e.class.name}")
  end

  # The Meta template a reminder goes with, its fields as named
  # parameters, in the words the bubble shows. Its quick replies need no
  # parameter: a tap comes back with the button's words, which the modèle
  # turns into its id. The time-to-live is set on the template at Meta,
  # not per message: our own clock (the attempt's expires_at) decides when
  # SMS takes over.
  def template(message)
    template = message.whatsapp_template || raise(ArgumentError, "message #{message.id} has no WhatsApp template")
    parameters = (message.fields || {}).map { |name, value| { type: "text", parameter_name: name.to_s, text: value.to_s } }
    { name: template.name, language: { code: template.language },
      components: parameters.any? ? [ { type: "body", parameters: } ] : nil }.compact
  end

  # The knock: its template, with the subject the agent chose. Its button
  # is a quick reply: the tap comes back with context.id, the knock's id.
  def knock(message)
    template = message.whatsapp_template || raise(ArgumentError, "message #{message.id} has no knock template")
    { name: template.name, language: { code: template.language },
      components: [ { type: "body", parameters: [
        { type: "text", parameter_name: WhatsappKnock::PARAMETER, text: WhatsappKnock.subject(message.knock_info["subject"]) }
      ] } ] }
  end

  # A reminder inside the window: the same words, free, with the modèle's
  # reply buttons (a call button can't be one: the template keeps it).
  def interactive(message)
    buttons = message.team_template&.reply_buttons.presence || raise(ArgumentError, "message #{message.id} has no reply buttons")
    { type: "button", body: { text: message.content },
      action: { buttons: buttons.first(TeamTemplate::REPLY_BUTTONS_MAX).map { |button| { type: "reply", reply: { id: button["id"], title: button["title"] } } } } }
  end

  # Step 3.
  def record(message, attempt, answer)
    Message.transaction do
      attempt.lock!
      if answer.accepted?
        accepted(message, attempt, answer)
      elsif answer.undetermined?
        undetermined(message, attempt, answer)
      else
        refused(message, attempt, answer)
      end
    end
  end

  def accepted(message, attempt, answer)
    # The `sent` webhook may have come first and adopted the id already.
    attempt.provider_message_id ||= answer.wamid
    attempt.status = "accepted" if attempt.pending?
    attempt.save!
    # The message stays held: the knock's statuses are not its own.
    return Result.new(outcome: :accepted, attempt:) if attempt.kind == "knock"

    message.lock!("FOR NO KEY UPDATE")
    if message.whatsapp_channel? && message.provider_message_id.nil?
      message.update!(provider_message_id: attempt.provider_message_id)
    end
    # Never backwards: a webhook may already have said delivered or read.
    message.record_provider_status!("submitted") if message.whatsapp_channel? && message.unsent_status?
    Result.new(outcome: :accepted, attempt:)
  end

  def undetermined(message, attempt, answer)
    # Pending it stays: Meta may have it. Only the details are kept.
    attempt.update!(error_details: { "lost" => answer.summary }) if attempt.pending?
    Rails.logger.warn("WhatsApp answer lost for message #{message.id}: #{answer.summary}")
    Sentry.capture_message("WhatsApp answer lost", level: :warning, fingerprint: [ "whatsapp-answer-lost" ],
      extra: { message_id: message.id, answer: answer.summary })
    Result.new(outcome: :undetermined, attempt:)
  end

  def refused(message, attempt, answer)
    # A `sent` webhook can't come for a send Meta refused; if the attempt
    # moved anyway, it is not ours to undo.
    return Result.new(outcome: :accepted, attempt:) unless attempt.pending?

    attempt.update!(status: "refused", error_code: answer.error_code,
      error_details: (answer.details || {}).merge("title" => WhatsappClient.scrubbed(answer.error_title), "outcome" => answer.outcome.to_s))
    # The person before the month's spend row, as `reserve` takes them: a
    # paid send to them reserving now waits, never deadlocks.
    WhatsappKnock.lock_recipient(message) if attempt.kind == "knock"
    WhatsappSpend.release!(message.phone_line_id, WhatsappSpend.month_of(attempt.created_at)) if attempt.price_cents.to_f.positive?

    # Missing configuration fails every send on the line: as Meta's account
    # errors, it switches the line off and SMS takes over.
    kind = if answer.setup then :account
    elsif answer.not_sent? then :not_sent
    else MetaErrors.kind(answer.error_code)
    end
    MetaErrors.report(message, attempt, kind)
    WhatsappTemplateStatus.refused!(message.whatsapp_template, attempt.error_code) if kind == :template && %w[template knock].include?(attempt.kind)
    if attempt.kind == "knock"
      # Whatever Meta said, the words go by SMS: held, they can't wait for
      # a « Réessayer » nobody would see.
      mark_unreachable(message) if kind == :person
      return Result.new(outcome: :refused, attempt:, error_kind: kind, fallback: WhatsappKnock.fall_back!(attempt, reason: kind))
    end
    case kind
    when :person
      mark_unreachable(message)
      fall_back(message, attempt, :refused, kind)
    when :window, :template, :account
      fall_back(message, attempt, :refused, kind)
    else
      # A reminder opening the conversation can't wait for an agent's
      # « Réessayer »: SMS takes over at once.
      return fall_back(message, attempt, :refused, kind) if attempt.kind == "template"

      # Temporary, unknown, or never reached Meta: « Réessayer ».
      message.lock!("FOR NO KEY UPDATE")
      report = { "error" => { "code" => answer.error_code, "title" => WhatsappClient.scrubbed(answer.error_title) }.compact }
      message.record_provider_status!("failed", report:) if message.whatsapp_channel? && message.unsent_status?
      Result.new(outcome: :refused, attempt:, error_kind: kind)
    end
  end

  def mark_unreachable(message)
    recipient = recipient_for(message)
    return unless recipient

    recipient.lock!
    recipient.update!(unreachable_at: Time.current)
  end

  def fall_back(message, attempt, outcome, reason)
    fallback = WhatsappFallback.take_over!(message, attempt:, reason:)
    Result.new(outcome:, attempt:, reason: (reason if outcome == :walled), error_kind: (reason if outcome == :refused), fallback:)
  end
end
