# Accepts every message and sends nothing: the stand-in for Vonage where no
# SMS may leave (see Provider.for).
class FakeProvider < Provider
  def submit(from:, to:, content:, reference: nil)
    Provider::Result.new(success: true, message_uuid: SecureRandom.uuid)
  end
end
