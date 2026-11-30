require "test_helper"

# Meta's media endpoints: a file's lookup, its download (the token going
# only to Meta's hosts), and an upload.
class WhatsappClientMediaTest < ActiveSupport::TestCase
  class FakeHttp
    attr_accessor :use_ssl, :open_timeout, :read_timeout, :write_timeout, :max_retries
    attr_reader :requests

    def initialize(&answer)
      @answer = answer
      @requests = []
    end

    def start = @started = true
    def started? = @started
    def finish = @started = false

    def request(request, &block)
      @requests << request
      response = @answer.call(request)
      block ? block.call(response) : response
    end
  end

  class StreamedResponse
    attr_reader :code

    def initialize(code, chunks)
      @code = code
      @chunks = chunks
    end

    def read_body(&block) = @chunks.each(&block)
  end

  def http_response(klass, code, body)
    response = klass.new("1.1", code, "")
    response.instance_variable_set(:@body, body)
    response.instance_variable_set(:@read, true)
    response
  end

  def with_http(http, hosts: [])
    Net::HTTP.stub(:new, ->(host, port) { hosts << host; assert_equal 443, port; http }) { yield }
  end

  test "looks a file up by its id, the token in the header" do
    http = FakeHttp.new do
      http_response(Net::HTTPOK, "200", { url: "https://lookaside.fbsbx.com/x?mid=1", file_size: "1234", sha256: "ab" }.to_json)
    end
    hosts = []

    media = with_http(http, hosts:) { WhatsappClient.new(token: "secret-token").media_info("1003383421387256") }

    assert media.ok?
    assert_equal [ "https://lookaside.fbsbx.com/x?mid=1", 1234, "ab" ], [ media.url, media.file_size, media.sha256 ]
    assert_equal [ "graph.facebook.com" ], hosts
    assert_equal "/v23.0/1003383421387256", http.requests.first.path
    assert_equal "Bearer secret-token", http.requests.first["Authorization"]
  end

  test "an id Meta doesn't know is gone; a bad token or Meta down is tried again" do
    gone = FakeHttp.new { http_response(Net::HTTPBadRequest, "400", { error: { code: 100 } }.to_json) }
    token = FakeHttp.new { http_response(Net::HTTPBadRequest, "400", { error: { code: 190 } }.to_json) }
    down = FakeHttp.new { http_response(Net::HTTPInternalServerError, "500", "") }

    assert with_http(gone) { WhatsappClient.new(token: "t").media_info("1") }.gone?
    assert_equal :error, with_http(token) { WhatsappClient.new(token: "t").media_info("1") }.outcome
    assert_equal :error, with_http(down) { WhatsappClient.new(token: "t").media_info("1") }.outcome
  end

  test "downloads from Meta's media host, with the token, into the file" do
    http = FakeHttp.new { StreamedResponse.new("200", [ "ab", "cd" ]) }
    hosts = []
    io = StringIO.new

    outcome = with_http(http, hosts:) do
      WhatsappClient.new(token: "secret-token").download_media("https://lookaside.fbsbx.com/x?mid=1", io, max_bytes: 10)
    end

    assert_equal :ok, outcome
    assert_equal "abcd", io.string
    assert_equal [ "lookaside.fbsbx.com" ], hosts
    assert_equal "Bearer secret-token", http.requests.first["Authorization"]
  end

  test "never sends the token to another host, nor over plain HTTP" do
    http = FakeHttp.new { flunk "no request" }

    [ "https://evil.example/x", "http://lookaside.fbsbx.com/x", "https://fbsbx.com.evil.example/x", "https://lookaside.fbsbx.com.evil.example/x" ].each do |url|
      outcome = with_http(http) { WhatsappClient.new(token: "t").download_media(url, StringIO.new, max_bytes: 10) }
      assert_equal "unexpected media host", outcome, url
    end
  end

  test "stops reading at the cap" do
    http = FakeHttp.new { StreamedResponse.new("200", [ "abcdef", "ghijkl" ]) }
    io = StringIO.new

    outcome = with_http(http) { WhatsappClient.new(token: "t").download_media("https://lookaside.fbsbx.com/x", io, max_bytes: 8) }

    assert_equal :too_big, outcome
    assert_equal "abcdef", io.string
  end

  test "uploads a file and returns Meta's id for it" do
    http = FakeHttp.new { http_response(Net::HTTPOK, "200", { id: "media.42" }.to_json) }

    answer = with_http(http) do
      WhatsappClient.new(token: "t").upload_media(phone_number_id: "1065", io: StringIO.new("%PDF"), content_type: "application/pdf", filename: "a.pdf")
    end

    assert answer.accepted?
    assert_equal "media.42", answer.media_id
    assert_equal "/v23.0/1065/media", http.requests.first.path
  end

  test "an upload that fails sent nothing" do
    http = FakeHttp.new { raise Net::ReadTimeout }

    answer = with_http(http) do
      WhatsappClient.new(token: "t").upload_media(phone_number_id: "1065", io: StringIO.new("x"), content_type: "image/jpeg", filename: "a.jpg")
    end

    assert answer.not_sent?
  end

  test "reads an account's templates, every page, and follows no page off Meta's host" do
    pages = [
      { data: [ { name: "rappel_rdv", language: "fr", status: "APPROVED", category: "UTILITY" } ],
        paging: { next: "https://graph.facebook.com/v23.0/102290129340398/message_templates?after=x" } },
      { data: [ { name: "rappel_atelier", language: "fr", status: "PAUSED", category: "UTILITY" } ] }
    ]
    http = FakeHttp.new { http_response(Net::HTTPOK, "200", pages.shift.to_json) }

    answer = with_http(http) { WhatsappClient.new(token: "secret-token").message_templates("102290129340398") }

    assert answer.ok?
    assert_equal %w[rappel_rdv rappel_atelier], answer.templates.map { |template| template["name"] }
    assert_equal "/v23.0/102290129340398/message_templates?fields=name%2Clanguage%2Cstatus%2Ccategory&limit=100", http.requests.first.path
    assert_equal "Bearer secret-token", http.requests.first["Authorization"]

    elsewhere = FakeHttp.new { http_response(Net::HTTPOK, "200", { data: [], paging: { next: "https://evil.example/next" } }.to_json) }
    assert_equal "unexpected paging host", with_http(elsewhere) { WhatsappClient.new(token: "t").message_templates("1") }.error
    down = FakeHttp.new { http_response(Net::HTTPInternalServerError, "500", "") }
    assert_not with_http(down) { WhatsappClient.new(token: "t").message_templates("1") }.ok?
  end
end
