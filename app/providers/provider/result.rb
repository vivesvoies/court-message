# What Provider#submit returns, the same for every provider, so that
# OutboundMessagesService does not depend on provider-specific response
# shapes (e.g. Vonage's Net::HTTP response).
class Provider::Result
  attr_reader :message_uuid, :error, :raw

  def initialize(success:, message_uuid: nil, queued: false, undetermined: false, error: nil, raw: nil)
    @success = success
    @message_uuid = message_uuid
    @queued = queued
    @undetermined = undetermined
    @error = error
    @raw = raw
  end

  # The provider accepted the message (sent or queued for sending).
  def success?
    @success
  end

  # The message is queued on our side and will be picked up asynchronously
  # (SMS gateways poll for their messages); it has not reached a carrier yet.
  def queued?
    @queued
  end

  # The connection broke after the request went out (a read timeout): the
  # provider may have taken the message or not. Never to be resent blindly.
  def undetermined?
    @undetermined
  end
end
