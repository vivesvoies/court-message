require "test_helper"

class ProviderTest < ActiveSupport::TestCase
  test "SMS on gateway lines go through our SIM gateways" do
    assert_instance_of(SmsGatewayProvider, Provider.for(sms(create(:gateway_phone_line))))
  end

  test "SMS on other lines, and without a line, go through Vonage" do
    with_fake_sms_provider(false) do
      assert_instance_of(VonageProvider, Provider.for(sms(create(:phone_line))))
      assert_instance_of(VonageProvider, Provider.for(sms(nil)))
    end
  end

  test "no SMS leaves where the fake provider is configured" do
    assert(Rails.configuration.x.fake_sms_provider, "the test environment must never reach Vonage")
    assert_instance_of(FakeProvider, Provider.for(sms(create(:phone_line))))
    assert_instance_of(SmsGatewayProvider, Provider.for(sms(create(:gateway_phone_line))), "gateways only queue, they stay real")
  end

  # A WhatsApp message on a gateway line must never be handed to the
  # gateway, which would send it as an SMS: it goes through
  # WhatsappProvider, never through Provider.for.
  test "a WhatsApp message gets no SMS provider" do
    message = build(:outbound_message, phone_line: create(:gateway_phone_line), channel: :whatsapp)

    assert_raises(ArgumentError) { Provider.for(message) }
  end

  test "every provider fulfils the contract" do
    [ FakeProvider, SmsGatewayProvider ].each do |klass|
      result = klass.new.submit(from: "+33644635900", to: "+33611111111", content: "Bonjour")

      assert_kind_of(Provider, klass.new)
      assert_instance_of(Provider::Result, result)
      assert(result.success?)
      assert(result.message_uuid.present?)
    end
    assert(VonageProvider < Provider)
  end

  test "never sends a message with a file as an SMS" do
    message = build(:outbound_message, media_status: "attached")

    assert_raises(ArgumentError) { Provider.for(message) }
  end

  test "a provider that forgets to submit says so" do
    assert_raises(NotImplementedError) { Class.new(Provider).new.submit(from: "a", to: "b", content: "c") }
  end

  private

  def sms(phone_line)
    build(:outbound_message, phone_line:)
  end

  def with_fake_sms_provider(value)
    previous = Rails.configuration.x.fake_sms_provider
    Rails.configuration.x.fake_sms_provider = value
    yield
  ensure
    Rails.configuration.x.fake_sms_provider = previous
  end
end
