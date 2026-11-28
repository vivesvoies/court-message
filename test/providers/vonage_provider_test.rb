require "test_helper"

class VonageProviderTest < ActiveSupport::TestCase
  test "reports network failures as a failed send instead of raising" do
    [ Net::OpenTimeout.new, Net::ReadTimeout.new, SocketError.new("getaddrinfo failed"),
      Errno::ECONNRESET.new, OpenSSL::SSL::SSLError.new("handshake failed") ].each do |error|
      result = provider_raising(error).submit(from: "+33644635900", to: "+33611111111", content: "Bonjour")

      assert_not(result.success?, error.class.name)
      assert_match(error.class.name, result.error)
    end
  end

  test "says when a network error leaves it unknown whether Vonage took the message" do
    { Net::OpenTimeout.new => false, SocketError.new("getaddrinfo failed") => false,
      Errno::ECONNREFUSED.new => false, OpenSSL::SSL::SSLError.new("handshake failed") => false,
      Net::ReadTimeout.new => true, Errno::ECONNRESET.new => true, EOFError.new => true }.each do |error, undetermined|
      result = provider_raising(error).submit(from: "+33644635900", to: "+33611111111", content: "Bonjour")

      assert_not(result.success?)
      assert_equal(undetermined, result.undetermined?, error.class.name)
    end
  end

  test "sends our reference as Vonage's client_ref" do
    sent = nil
    messaging = Object.new
    messaging.define_singleton_method(:send) do |**kwargs|
      sent = kwargs
      response = Object.new
      response.define_singleton_method(:http_response) { Net::HTTPAccepted.new("1.1", "202", "Accepted") }
      response.define_singleton_method(:message_uuid) { "vonage-uuid" }
      response
    end
    provider = Vonage::Client.stub(:new, Struct.new(:messaging).new(messaging)) { VonageProvider.new }

    result = provider.submit(from: "+33644635900", to: "+33611111111", content: "Bonjour", reference: "ref-1")

    assert(result.success?)
    assert_equal("ref-1", sent[:client_ref])
  end

  private

  def provider_raising(error)
    messaging = Object.new
    messaging.define_singleton_method(:send) { |**| raise error }
    client = Struct.new(:messaging).new(messaging)

    Vonage::Client.stub(:new, client) { VonageProvider.new }
  end
end
