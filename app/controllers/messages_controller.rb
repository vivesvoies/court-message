class MessagesController < ApplicationController
  authorize_resource except: %i[retry send_by_sms]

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

    # The way it goes is decided now, once, and shown on the bubble. A person
    # our SMS don't reach, outside a WhatsApp window, gets nothing unless the
    # agent asked for the SMS anyway (« Envoyer quand même »).
    route = ChannelRouting.new(@message, sms_anyway: params[:sms_anyway].present?).decide
    if route.blocked?
      @message.errors.add(:base, I18n.t("messages.blocked"))
      return handle_response_with_errors
    end
    apply_route(route)

    if @message.save
      outbound = OutboundMessagesService.new(@message)

      if outbound.submit!
        respond_to do |format|
          format.turbo_stream
          format.html { redirect_to [ @conversation.team, @conversation ] }
        end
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

      # The lost attempt is settled by hand: it no longer blocks a new one,
      # and a late webhook for it lands on it, never on the message.
      @message.attempts.pending.update_all(status: "abandoned", updated_at: Time.current) if lost
      @message.prepare_retry
      @message.status = :unsent
      # Routed again, as a new message would be: a WhatsApp window may have
      # closed since. A channel pinned (by the agent, or by SMS taking over)
      # stays. An agent asking again for an SMS gets it, refused or not.
      apply_route(ChannelRouting.new(@message, sms_anyway: true).decide)
      @message.save!
    end
    return head :unprocessable_entity unless retrying

    OutboundMessagesService.new(@message).submit!

    respond_to do |format|
      format.turbo_stream { render turbo_stream: turbo_stream.replace(@message, partial: "messages/message", locals: { message: @message }) }
      format.html { redirect_to [ @message.conversation.team, @message.conversation ] }
    end
  end

  # « Envoyer par SMS » under a WhatsApp message that WhatsApp has not
  # confirmed, or that Meta refused for a while (too many messages, a
  # temporary error): the same words go by SMS, once (two clicks, or two
  # agents, switch it once). An unconfirmed WhatsApp copy may still arrive.
  def send_by_sms
    @message = Message.find(params[:id])
    authorize! :create, @message

    switched = if !@message.whatsapp_channel? || @message.conversation.contact.sms_refused?
      nil
    elsif @message.failed_status?
      # Meta refused its last attempt: nothing is out on WhatsApp.
      attempt = @message.attempts.order(:id).last
      WhatsappFallback.take_over!(@message, attempt:, reason: :agent, statuses: %w[failed]) if attempt&.status == "refused"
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

  private

  def apply_route(route)
    @message.channel = route.channel
    @message.channel_pinned = route.pinned
    @message.phone_line = route.phone_line if route.whatsapp?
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
