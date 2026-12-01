class MessagesController < ApplicationController
  authorize_resource except: %i[retry send_by_sms reminder reminder_preview]

  def new
    @message = Message.new
    @message.conversation = Conversation.find(params[:conversation_id])
    authorize! :new, @message
  end

  def create
    # Should preload conversation in order to get contact's phone number.
    @message = Message.new(message_params)
    authorize! :create, @message

    @message.sender = Current.user
    @conversation = @message.conversation
    return handle_response_with_errors unless take_file(params.dig(:message, :media))
    return handle_response_with_errors unless take_team_template

    # The way it goes is decided now, once, and shown on the bubble. A person
    # our SMS don't reach, outside a WhatsApp window, gets nothing unless the
    # agent asked for the SMS anyway (« Envoyer quand même »). A file goes
    # on WhatsApp or not at all. Free words the agent chose to send « par
    # WhatsApp » outside the window wait behind a knock (WhatsappKnock).
    route = ChannelRouting.new(@message, sms_anyway: params[:sms_anyway].present?,
      knock: params.dig(:message, :knock).present?).decide
    if route.blocked?
      @message.errors.add(:base, I18n.t(route.reason == :media_needs_whatsapp ? "messages.media_needs_whatsapp" : "messages.blocked"))
      return handle_response_with_errors
    end
    apply_route(route)
    WhatsappKnock.hold(@message, template: route.whatsapp_template, subject: params.dig(:message, :knock_subject)) if route.knock?

    saved = save_once
    return respond_sent if saved == :already_sent

    if saved
      outbound = OutboundMessagesService.new(@message)

      if outbound.submit!
        respond_sent
      else
        handle_response_with_errors
      end
    else
      handle_response_with_errors
    end
  end

  # Sends an undelivered message again (the "↺ Réessayer" link under it).
  def retry
    @message = Message.find(params[:id])
    authorize! :create, @message

    # Two clicks at once (or two agents) would both see "undeliverable" and
    # send twice through Vonage. The row lock makes the second wait, then
    # find the message queued. The provider is called after the lock.
    retrying = Message.transaction do
      # Locks in the order every WhatsApp path takes them: the attempt (a
      # status webhook locks it first), then the message.
      @message.attempts.pending.lock.to_a
      @message.lock!
      # A WhatsApp send whose answer was lost may also be sent again, by an
      # agent only: its bubble says it may already have gone out.
      lost = WhatsappProvider.answer_lost?(@message)
      next false unless @message.retryable? || lost

      # Routed again, as a new message would be: a WhatsApp window may have
      # closed since. A channel pinned (by the agent, or by SMS taking over)
      # stays. An agent asking again for an SMS gets it, refused or not. A
      # file waits for the person to write on WhatsApp again.
      route = ChannelRouting.new(@message, sms_anyway: true).decide
      next :media_needs_whatsapp if route.blocked?

      # The lost attempt is settled by hand: it no longer blocks a new one,
      # and a late webhook for it lands on it, never on the message.
      @message.attempts.pending.update_all(status: "abandoned", updated_at: Time.current) if lost
      @message.prepare_retry
      @message.status = :unsent
      apply_route(route)
      @message.save!
    end
    return head :unprocessable_entity unless retrying
    if retrying == :media_needs_whatsapp
      flash.now[:notice] = I18n.t("messages.media_needs_whatsapp")
      return render :create, formats: :turbo_stream, status: :unprocessable_entity
    end

    OutboundMessagesService.new(@message).submit!

    respond_to do |format|
      format.turbo_stream { render turbo_stream: turbo_stream.replace(@message, partial: "messages/message", locals: { message: @message }) }
      format.html { redirect_to [ @message.conversation.team, @message.conversation ] }
    end
  end

  # « Envoyer par SMS » under a WhatsApp message that WhatsApp has not
  # confirmed, that Meta refused for a while (too many messages, a
  # temporary error), or whose knock nobody tapped for a day: the same words go by SMS, once (two clicks, or two
  # agents, switch it once). An unconfirmed WhatsApp copy may still arrive.
  def send_by_sms
    @message = Message.find(params[:id])
    authorize! :create, @message

    # SMS can't carry a file.
    switched = if !@message.whatsapp_channel? || @message.media? || @message.conversation.contact.sms_refused?
      nil
    elsif @message.failed_status?
      # Meta refused its last attempt: nothing is out on WhatsApp.
      attempt = @message.attempts.order(:id).last
      WhatsappFallback.take_over!(@message, attempt:, reason: :agent, statuses: %w[failed]) if attempt&.status == "refused"
    elsif @message.held?
      # Not tapped after a day: the agent may send the words by SMS. A tap
      # that released them first wins (take_over! matches a held message
      # only).
      # A message that joined another one's knock waits behind that
      # message's attempt.
      Message.transaction do
        attempt = MessageAttempt.lock.find_by(id: @message.knock_attempt_id, kind: "knock")
        next unless attempt && @message.knock_untapped?

        WhatsappFallback.take_over!(@message, attempt:, reason: :agent).tap { WhatsappKnock.settle_lost!(attempt) }
      end
    elsif @message.delivery_unconfirmed? && @message.provider_message_id
      attempt = @message.attempts.find_by(provider_message_id: @message.provider_message_id)
      WhatsappFallback.take_over!(@message, attempt:, reason: :agent) if attempt
    end
    return head :unprocessable_entity unless switched == :sms

    @message.reload
    respond_to do |format|
      format.turbo_stream { render turbo_stream: turbo_stream.replace(@message, partial: "messages/message", locals: { message: @message }) }
      format.html { redirect_to [ @message.conversation.team, @message.conversation ] }
    end
  end

  # The form of a team's modèle (« Rappel de rendez-vous »), in the
  # composer: one input per field, and its preview.
  def reminder
    load_team_template
    @last_words = last_words
  end

  # What the person will receive, word for word, and which way it goes:
  # rendered here, as it will be sent, so the preview can't drift from it.
  def reminder_preview
    load_team_template
    @filled = @team_template.fill(params.dig(:message, :fields) || {})
    @message = Message.new(conversation: @conversation, team_template: @team_template, content: @filled.content,
      fields: @filled.words, event_at: @filled.event_at)
    @route = ChannelRouting.new(@message).decide
  end

  private

  def load_team_template
    @conversation = Conversation.find(params[:conversation_id])
    authorize! :create, Message.new(conversation: @conversation)
    @team_template = @conversation.team.team_templates.find(params[:team_template_id])
  end

  # What this contact's last message from the modèle said for the fields
  # that repeat (conseiller, lieu, activité): reminders are often sent for
  # a colleague's appointment, so never the agent's own name.
  def last_words
    words = @conversation.messages.where(team_template: @team_template).where.not(fields: nil)
      .reorder(created_at: :desc).pick(:fields) || {}
    repeatable = @team_template.fields.select { |field| %w[member place text].include?(field["type"]) }.map { |field| field["name"] }
    words.slice(*repeatable)
  end

  # A message written from a team's modèle: its text is rendered here
  # from the fields, never taken from the browser, and the appointment
  # kept. False, with the errors on the message, when a field is missing
  # or wrong.
  def take_team_template
    id = params.dig(:message, :team_template_id)
    return true if id.blank?

    @message.team_template = @conversation.team.team_templates.find(id)
    filled = @message.team_template.fill(params.dig(:message, :fields) || {})
    filled.errors.each { |error| @message.errors.add(:base, error) }
    return false unless filled.valid?

    @message.assign_attributes(content: filled.content, fields: filled.words, event_at: filled.event_at)
    true
  end

  def respond_sent
    respond_to do |format|
      format.turbo_stream { render :create }
      format.html { redirect_to [ @conversation.team, @conversation ] }
    end
  end

  # A file takes long to reach Meta: a request the agent gave up on, then
  # sent again from the same form (the composer keeps a form that got no
  # answer), must not send the file twice. The form carries a token, new
  # for each file chosen and after each send; a message already saved with
  # it is the one this form sent. Under an advisory lock on the token: two
  # submissions at once see each other.
  def save_once
    token = params.dig(:message, :client_token).to_s
    # A reminder or a knock too: paid, and words the person reads twice.
    return @message.save unless (@message.media? || @message.team_template_id || @message.held?) && token.match?(/\A[0-9a-f-]{36}\z/)

    Message.transaction do
      Message.connection.execute(Message.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "message-form-#{token}" ]))
      if Message.where(conversation: @conversation, sender: Current.user, created_at: 1.hour.ago..)
          .where("provider_info->>'client_token' = ?", token).exists?
        next :already_sent
      end

      @message.provider_info = (@message.provider_info || {}).merge("client_token" => token)
      @message.save
    end
  end

  def apply_route(route)
    @message.channel = route.channel
    @message.channel_pinned = route.pinned
    @message.phone_line = route.phone_line if route.whatsapp?
    # A reminder opening the conversation goes with its Meta template;
    # inside the window, or by SMS, without.
    @message.whatsapp_template = route.whatsapp_template unless route.reason == :pinned
  end

  # The photo or PDF joined to the message, if any: read from its bytes,
  # within Meta's limits. The agent's words go with it as its caption.
  # False, with the error on the message, when it can't go.
  def take_file(upload)
    return true if upload.blank?

    unless upload.respond_to?(:tempfile)
      @message.errors.add(:base, I18n.t("messages.media_errors.type"))
      return false
    end
    type = WhatsappMedia.detect(upload.tempfile)
    kind = WhatsappMedia::SENT_TYPES[type]
    max = kind == "image" ? WhatsappMedia::MAX_SENT_IMAGE_BYTES : WhatsappMedia::MAX_BYTES
    if kind.nil?
      @message.errors.add(:base, I18n.t("messages.media_errors.type"))
    elsif upload.size > max
      @message.errors.add(:base, I18n.t("messages.media_errors.too_big", max: helpers.number_to_human_size(max, locale: :fr)))
    elsif @message.content.to_s.strip.length > WhatsappMedia::MAX_CAPTION_LENGTH
      @message.errors.add(:base, I18n.t("messages.media_errors.caption_too_long", max: WhatsappMedia::MAX_CAPTION_LENGTH))
    end
    return false if @message.errors.any?

    filename = ActiveStorage::Filename.new(upload.original_filename.presence || "fichier.#{WhatsappMedia::EXTENSIONS[type]}").sanitized
    @message.media.attach(io: upload.tempfile, filename:, content_type: type, identify: false,
      metadata: { "identified" => true, "analyzed" => true })
    caption = @message.content.to_s.strip.presence
    @message.media_status = "attached"
    @message.provider_info = (@message.provider_info || {}).merge(
      "media" => { "kind" => kind, "caption" => caption, "filename" => (filename if kind == "document") }.compact
    )
    @message.content = caption || @message.media_content
    true
  end

  def message_params
    params.fetch(:message).permit(:conversation_id, :content)
  end

  def handle_response_with_errors
    respond_to do |format|
      format.html {
        flash.now[:notice] = @message.errors.full_messages.join(", ")
        render :new, status: :unprocessable_entity
      }
      format.turbo_stream {
        flash.now[:notice] = @message.errors.full_messages.join(", ")
        # Unprocessable: the composer keeps the agent's words.
        render :create, status: (@message.errors.any? ? :unprocessable_entity : :ok)
      }
    end
  end
end
