require "test_helper"

class WhatsappClientTest < ActiveSupport::TestCase
  # Stands for Net::HTTP: records the request, answers as told.
  class FakeHttp
    attr_accessor :use_ssl, :open_timeout, :read_timeout, :write_timeout, :max_retries
    attr_reader :last_request

    def initialize(connect: nil, &answer)
      @connect = connect
      @answer = answer
    end

    def start
      raise @connect if @connect
      @started = true
    end

    def started? = @started

    def finish
      @started = false
    end

    def request(request)
      @last_request = request
      @answer.call
    end
  end

  def http_response(klass, code, body)
    response = klass.new("1.1", code, "")
    response.instance_variable_set(:@body, body)
    response.instance_variable_set(:@read, true)
    response
  end

  def send_with(http, token: "secret-token")
    Net::HTTP.stub(:new, ->(host, port) { assert_equal [ "graph.facebook.com", 443 ], [ host, port ]; http }) do
      WhatsappClient.new(token:).send_message(phone_number_id: "1065", payload: { to: "33639980041", type: "text", text: { body: "Bonjour" } })
    end
  end

  test "posts the message with the token in the header only, and returns Meta's id" do
    http = FakeHttp.new { http_response(Net::HTTPOK, "200", { messages: [ { id: "wamid.abc", message_status: "accepted" } ] }.to_json) }

    answer = send_with(http)

    assert answer.accepted?
    assert_equal "wamid.abc", answer.wamid
    assert_equal "/v23.0/1065/messages", http.last_request.path
    assert_equal "Bearer secret-token", http.last_request["Authorization"]
    assert_not_includes http.last_request.path + http.last_request.body, "secret-token"
    assert_equal "whatsapp", JSON.parse(http.last_request.body)["messaging_product"]
    assert_equal [ true, 3, 10, 0 ], [ http.use_ssl, http.open_timeout, http.read_timeout, http.max_retries ],
      "TLS, short timeouts, and never a retry behind our back"
  end

  test "reads Meta's refusal and its code: nothing was sent" do
    body = { error: { message: "(#131026) Message undeliverable to +33 6 39 98 00 41", code: 131026, type: "OAuthException" } }.to_json
    answer = send_with(FakeHttp.new { http_response(Net::HTTPBadRequest, "400", body) })

    assert answer.refused?
    assert_equal "131026", answer.error_code
    assert_not_includes answer.summary, "39 98", "no number in what reaches Sentry"
  end

  test "an answer that may hide a send is undetermined, never refused" do
    [
      FakeHttp.new { http_response(Net::HTTPInternalServerError, "500", "") },
      FakeHttp.new { http_response(Net::HTTPOK, "200", "{}") },
      FakeHttp.new { raise Net::ReadTimeout },
      FakeHttp.new { raise Errno::ECONNRESET },
      # Since OpenSSL 3, a TLS EOF while reading the answer is an SSLError.
      FakeHttp.new { raise OpenSSL::SSL::SSLError, "SSL_read: unexpected eof" },
      FakeHttp.new { raise Errno::ECONNREFUSED },
      FakeHttp.new { raise Net::HTTPBadResponse, "wrong status line" }
    ].each do |http|
      assert send_with(http).undetermined?
    end
  end

  test "a request that never reached Meta is not sent" do
    [ Net::OpenTimeout, Errno::ECONNREFUSED, SocketError, OpenSSL::SSL::SSLError ].each do |error|
      assert send_with(FakeHttp.new(connect: error) { flunk "no request without a connection" }).not_sent?, error.name
    end
  end

  test "without a token nothing is called" do
    http = FakeHttp.new { flunk "no request without a token" }

    answer = send_with(http, token: nil)
    assert answer.not_sent?
    assert answer.setup, "a line problem, not this message's"
    assert_nil http.last_request
  end

  test "scrubs numbers from what goes to Sentry" do
    assert_equal "Recipient … not in allowed list", WhatsappClient.scrubbed("Recipient +33 6 39 98 00 41 not in allowed list")
    assert_equal "code 131026", WhatsappClient.scrubbed("code 131026"), "error codes are short enough to stay"
  end
end
