# The contract every way of sending an SMS fulfils. OutboundMessagesService
# only talks to it; Provider.for picks the implementation for a line.
class Provider
  # The provider behind a phone line: our SIM gateways for their lines,
  # Vonage otherwise (including messages without a line, which use the
  # legacy number). Where no SMS may leave (config.x.fake_sms_provider, set
  # in the test environment), Vonage is replaced by FakeProvider.
  def self.for(phone_line)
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
