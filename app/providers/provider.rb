# The contract every way of sending a message fulfils.
# OutboundMessagesService only talks to it; Provider.for picks the
# implementation for a message.
class Provider
  # The provider for a message, chosen by its channel: the channel decides
  # now that one line carries SMS and WhatsApp. No WhatsApp provider exists
  # yet, and a WhatsApp message must never leave as an SMS by default: asking
  # for one is a bug, raised rather than routed.
  def self.for(message)
    raise ArgumentError, "no provider sends #{message.channel} messages yet" unless message.sms_channel?
    # SMS can't carry a file: a message with one is never sent as an SMS.
    raise ArgumentError, "message #{message.id} has a file, which SMS can't carry" if message.media?

    for_sms_line(message.phone_line)
  end

  # The provider behind a phone line's SMS: our SIM gateways for their lines,
  # Vonage otherwise (including messages without a line, which use the
  # legacy number). Where no SMS may leave (config.x.fake_sms_provider, set
  # in the test environment), Vonage is replaced by FakeProvider.
  def self.for_sms_line(phone_line)
    return SmsGatewayProvider.new if phone_line&.sms_gateway_provider?

    Rails.configuration.x.fake_sms_provider ? FakeProvider.new : VonageProvider.new
  end

  # Hands one SMS to the provider and returns a Provider::Result. Provider
  # and network trouble is a failed result, never an exception, so every
  # caller (an agent's send, the fallback run) can record what happened.
  # `reference` is ours, unique per attempt: a provider that echoes it in
  # its callbacks lets us find the message even when its answer was lost.
  def submit(from:, to:, content:, reference: nil)
    raise NotImplementedError, "#{self.class} must implement #submit"
  end
end
