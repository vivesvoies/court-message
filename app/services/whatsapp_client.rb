require "net/http"

# The HTTP side of Meta's WhatsApp Cloud API (Graph API), and nothing else:
# no state, no retry, no logging of what it sends. WhatsappProvider#submit
# is its only caller for the messages endpoint (a test fails if another
# appears): that method holds the walls against sending twice and against
# spending.
#
# Every answer is an Answer, never an exception, sorted by what it tells
# about the message:
# - :accepted: Meta took it, with its id (wamid);
# - :refused: Meta said no, with its error code: nothing was sent;
# - :not_sent: the request never reached Meta (no token, DNS, connection
#   refused, TLS, open timeout): nothing was sent;
# - :undetermined: the request went out and the answer was lost (read
#   timeout, connection reset, 5xx, unreadable body): Meta may have taken
#   it. Never to be resent by anything automatic.
#
# The token (WHATSAPP_ACCESS_TOKEN) goes in the Authorization header only:
# never in a URL, a log line or an error. Errors may quote a number (Meta's
# titles sometimes do): `scrubbed` removes digits before anything reaches
# Sentry.
class WhatsappClient
  API_VERSION = "v23.0".freeze
  HOST = "graph.facebook.com".freeze
  OPEN_TIMEOUT = 3
  READ_TIMEOUT = 10

  # Failures while connecting, before the request reaches Meta. Only the
  # connection is guarded by them: once it is open, any failure (a TLS EOF
  # while reading, a reset, a malformed answer) may come after Meta took
  # the message.
  NOT_SENT_ERRORS = [
    Net::OpenTimeout, SocketError, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, OpenSSL::SSL::SSLError
  ].freeze

  # `setup`: our configuration is missing (no token, no number id): every
  # send on the line would meet it.
  Answer = Struct.new(:outcome, :wamid, :error_code, :error_title, :http_status, :details, :setup, keyword_init: true) do
    def accepted? = outcome == :accepted
    def refused? = outcome == :refused
    def not_sent? = outcome == :not_sent
    def undetermined? = outcome == :undetermined

    # What support needs, digits removed: safe for Sentry and logs.
    def summary
      [ outcome, (http_status && "HTTP #{http_status}"), (error_code && "code #{error_code}"),
        WhatsappClient.scrubbed(error_title) ].compact_blank.join(", ")
    end
  end

  # Digits that could be a phone number (8 or more, spaces, dots and dashes
  # between them) become « … ». Meta's error codes (6 digits) stay.
  def self.scrubbed(text)
    text.to_s.gsub(/\+?\d(?:[\s.\-]?\d){7,}/, "…").truncate(200)
  end

  def initialize(token: ENV["WHATSAPP_ACCESS_TOKEN"])
    @token = token.to_s.strip.presence
  end

  # POSTs a message (`payload`, without messaging_product) from a line's
  # WhatsApp number.
  def send_message(phone_number_id:, payload:)
    return Answer.new(outcome: :not_sent, setup: true, error_title: "WHATSAPP_ACCESS_TOKEN is not set") unless @token
    return Answer.new(outcome: :not_sent, setup: true, error_title: "the line has no WhatsApp phone number id") if phone_number_id.blank?

    http = connection
    begin
      http.start
    rescue *NOT_SENT_ERRORS => e
      return Answer.new(outcome: :not_sent, error_title: e.class.name)
    end

    begin
      read(http.request(request("/#{API_VERSION}/#{phone_number_id}/messages", { messaging_product: "whatsapp" }.merge(payload))))
    rescue StandardError => e
      # Anything once the request may be out (a reset, a TLS EOF, a
      # malformed answer): Meta may have the message.
      Answer.new(outcome: :undetermined, error_title: e.class.name)
    ensure
      http.finish if http.started?
    end
  end

  private

  def connection
    http = Net::HTTP.new(HOST, 443)
    http.use_ssl = true
    http.open_timeout = OPEN_TIMEOUT
    http.read_timeout = READ_TIMEOUT
    http.write_timeout = READ_TIMEOUT
    # Net::HTTP retries an idempotent request once on its own; a POST is
    # not idempotent, and a second try must never happen behind our back.
    http.max_retries = 0
    http
  end

  def request(path, body)
    request = Net::HTTP::Post.new(path)
    request["Authorization"] = "Bearer #{@token}"
    request["Content-Type"] = "application/json"
    request.body = body.to_json
    request
  end

  def read(response)
    status = response.code.to_i
    body = parse(response.body)

    if status.between?(200, 299)
      wamid = body&.dig("messages", 0, "id").presence
      return Answer.new(outcome: :undetermined, http_status: status, error_title: "no message id in Meta's answer") unless wamid

      Answer.new(outcome: :accepted, wamid:, http_status: status, details: body["messages"].first.except("id"))
    elsif status.between?(400, 499)
      # Meta read the request and turned it down: nothing was sent.
      error = body&.dig("error").is_a?(Hash) ? body["error"] : {}
      Answer.new(outcome: :refused, http_status: status, error_code: error["code"]&.to_s,
        error_title: error.dig("error_data", "details").presence || error["message"],
        details: error.slice("code", "error_subcode", "type", "fbtrace_id"))
    else
      # A 5xx, or a status we don't expect: Meta may have taken the message.
      Answer.new(outcome: :undetermined, http_status: status, error_title: "unexpected answer from Meta")
    end
  end

  def parse(body)
    parsed = JSON.parse(body.to_s)
    parsed.is_a?(Hash) ? parsed : nil
  rescue JSON::ParserError
    nil
  end
end
