# This class is responsible for sending outbound messages.
# It will create a Message instance with a status of not-yet-delivered.
# Supports SMS through Vonage (API) and through our own SMS gateways
# (SIM modems polling the app, see SmsGatewayProvider).
class OutboundMessagesService
  attr_reader :message

  def initialize(message, provider = nil)
    @message = message
    @message.status = :unsent
    # Routed from the message's own team so sends work identically from
    # requests, rake tasks (fallback re-routing) and the console.
    @message.phone_line ||= PhoneLine.route_for(@message.conversation&.team)

    @provider = provider || Provider.for(@message.phone_line)
  end

  # The attempt is saved before the provider is called: if the app dies
  # between the two, the message is not lost but shows up as a submission
  # without an answer (SmsGatewayHealthService), and a Vonage callback still
  # finds it by its reference (Message.find_by_submission_reference). It may
  # have gone out, so nothing resends it automatically.
  def submit!
    @message.provider_info = (@message.provider_info || {}).merge(
      "submission" => { "reference" => SecureRandom.uuid, "at" => Time.current.utc.iso8601 }
    )
    # A previous line's uuid (a gateway's, before a fallback) is not this
    # attempt's: until the provider answers, the message has none.
    @message.outbound_uuid = nil
    # An invalid message never reaches a provider.
    return false unless @message.save

    to = @message.conversation.contact.phone
    result = @provider.submit(
      from: from_number, to:, content: @message.content,
      reference: @message.provider_info.dig("submission", "reference")
    )

    # Queued messages stay "unsent" until the gateway picks them up and
    # reports back; direct API sends move straight to "submitted".
    outcome = if result.success?
      result.queued? ? "unsent" : "submitted"
    elsif result.undetermined?
      # It may have gone out: no "failed", which would offer Réessayer. The
      # message stays unsent without a uuid, which the Vonage callback (by
      # reference) or the unanswered-submission alert will settle.
      nil
    else
      "failed"
    end
    # Locked and reloaded: a Vonage callback can beat this save and record
    # what the network said (adopting the uuid by reference), which this
    # older copy must not overwrite.
    @message.with_lock("FOR NO KEY UPDATE") do
      @message.outbound_uuid = result.message_uuid if result.message_uuid
      @message.status = outcome if outcome && Message::FINAL_STATUSES.exclude?(@message.status)
      @message.save
    end

    if result.success? || result.undetermined?
      Sentry.capture_message("Provider answer lost for message #{@message.id}: #{result.error}", level: :warning) if result.undetermined?
      true
    else
      if result.error
        Sentry.capture_message(
          "Outbound message failed in OutboundMessagesService: Message UUID #{result.message_uuid}, #{result.error}"
        )
      end
      false
    end
  end

  private

  def from_number
    @message.phone_line&.phone || PhoneLine.legacy_number
  end
end
