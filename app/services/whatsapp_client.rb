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
# Files (photos, voice notes, PDF) have three methods of their own, none of
# which sends anything to a person: `media_info` and `download_media` fetch
# what a person sent, `upload_media` hands Meta a file before
# WhatsappProvider#submit sends it.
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
  # A file of 20 MB on a slow link.
  FILE_TIMEOUT = 60
  # An upload runs while the agent waits: at most 5 MB for a photo.
  UPLOAD_TIMEOUT = 20
  # Where Meta serves the files people send (`lookaside.fbsbx.com` today).
  # The token goes to these hosts and to HOST, over HTTPS, and nowhere else.
  MEDIA_HOSTS = [ /\A(?:[a-z0-9-]+\.)*fbsbx\.com\z/, /\A(?:[a-z0-9-]+\.)*fbcdn\.net\z/ ].freeze

  # Failures while connecting, before the request reaches Meta. Only the
  # connection is guarded by them: once it is open, any failure (a TLS EOF
  # while reading, a reset, a malformed answer) may come after Meta took
  # the message.
  NOT_SENT_ERRORS = [
    Net::OpenTimeout, SocketError, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, OpenSSL::SSL::SSLError
  ].freeze

  # `setup`: our configuration is missing (no token, no number id): every
  # send on the line would meet it.
  # `media_id`: what Meta calls a file we uploaded (upload_media).
  Answer = Struct.new(:outcome, :wamid, :error_code, :error_title, :http_status, :details, :setup, :media_id, keyword_init: true) do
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

  # What Meta says about a file a person sent, by its id (valid 7 days):
  # - :ok, with a `url` to download it from (valid 5 minutes), its
  #   `file_size` and `sha256` (hex);
  # - :gone: Meta doesn't know this id (any more): it will never come;
  # - :error: anything else (no token, network, Meta down): try again later.
  Media = Struct.new(:outcome, :url, :file_size, :sha256, :error, keyword_init: true) do
    def ok? = outcome == :ok
    def gone? = outcome == :gone
  end

  class TooBig < StandardError; end

  def media_info(media_id)
    return Media.new(outcome: :error, error: "WHATSAPP_ACCESS_TOKEN is not set") unless @token
    return Media.new(outcome: :gone, error: "no media id") if media_id.blank?

    response = get(URI::HTTPS.build(host: HOST, path: "/#{API_VERSION}/#{ERB::Util.url_encode(media_id.to_s)}"))
    body = parse(response.body)
    status = response.code.to_i
    if status.between?(200, 299) && body&.dig("url").present?
      Media.new(outcome: :ok, url: body["url"], file_size: Integer(body["file_size"].to_s, exception: false), sha256: body["sha256"])
    elsif status == 404 || (status == 400 && body&.dig("error", "code").to_s == "100")
      # Code 100: no object with this id. A bad token (190) is ours to fix.
      Media.new(outcome: :gone, error: "HTTP #{status}")
    else
      Media.new(outcome: :error, error: "HTTP #{status}#{" code #{body.dig('error', 'code')}" if body&.dig('error', 'code')}")
    end
  rescue StandardError => e
    Media.new(outcome: :error, error: e.class.name)
  end

  # Streams the file at `url` (from media_info) into `io`, up to
  # `max_bytes`. Returns :ok, :too_big (stopped at the cap), or an error
  # string. The token is sent only to Meta's media hosts, over HTTPS, and a
  # redirect is never followed.
  def download_media(url, io, max_bytes:)
    return "WHATSAPP_ACCESS_TOKEN is not set" unless @token

    uri = URI.parse(url.to_s)
    return "unexpected media host" unless uri.is_a?(URI::HTTPS) && MEDIA_HOSTS.any? { |host| host.match?(uri.host.to_s) }

    outcome = nil
    with_connection(uri.host, read_timeout: FILE_TIMEOUT) do |http|
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{@token}"
      # Meta's media host answers an empty user agent with an error page.
      request["User-Agent"] = "court-message"
      http.request(request) do |response|
        next outcome = "HTTP #{response.code}" unless response.code.to_i == 200

        size = 0
        response.read_body do |chunk|
          size += chunk.bytesize
          # Raised to drop the connection: the rest is never read.
          raise TooBig if size > max_bytes

          io.write(chunk)
        end
        outcome = :ok
      end
    end
    outcome
  rescue TooBig
    :too_big
  rescue StandardError => e
    e.class.name
  end

  # Hands Meta a file to send from the line's number. Nothing reaches the
  # person: a lost answer only leaves an unused file at Meta, so an upload
  # can always be made again. :accepted with the `media_id`, or :refused /
  # :not_sent.
  def upload_media(phone_number_id:, io:, content_type:, filename:)
    return Answer.new(outcome: :not_sent, setup: true, error_title: "WHATSAPP_ACCESS_TOKEN is not set") unless @token
    return Answer.new(outcome: :not_sent, setup: true, error_title: "the line has no WhatsApp phone number id") if phone_number_id.blank?

    request = Net::HTTP::Post.new("/#{API_VERSION}/#{phone_number_id}/media")
    request["Authorization"] = "Bearer #{@token}"
    request.set_form([ [ "messaging_product", "whatsapp" ], [ "type", content_type ],
                       [ "file", io, { filename:, content_type: } ] ], "multipart/form-data")
    response = with_connection(HOST, read_timeout: UPLOAD_TIMEOUT) { |http| http.request(request) }
    body = parse(response.body)
    status = response.code.to_i
    if status.between?(200, 299) && body&.dig("id").present?
      Answer.new(outcome: :accepted, media_id: body["id"].to_s, http_status: status)
    elsif status.between?(400, 499)
      error = body&.dig("error").is_a?(Hash) ? body["error"] : {}
      Answer.new(outcome: :refused, http_status: status, error_code: error["code"]&.to_s,
        error_title: error.dig("error_data", "details").presence || error["message"])
    else
      Answer.new(outcome: :not_sent, http_status: status, error_title: "media upload: unexpected answer from Meta")
    end
  rescue StandardError => e
    Answer.new(outcome: :not_sent, error_title: "media upload: #{e.class.name}")
  end

  # What Meta holds for a WhatsApp Business account's templates: :ok with
  # `templates` (name, language, status, category), every page read, or
  # :error. Reads only: the app never makes nor changes a template.
  Templates = Struct.new(:outcome, :templates, :error, keyword_init: true) do
    def ok? = outcome == :ok
  end
  TEMPLATE_PAGES_MAX = 20

  def message_templates(business_account_id)
    return Templates.new(outcome: :error, error: "WHATSAPP_ACCESS_TOKEN is not set") unless @token
    return Templates.new(outcome: :error, error: "no WhatsApp Business account id") if business_account_id.blank?

    templates = []
    uri = URI::HTTPS.build(host: HOST, path: "/#{API_VERSION}/#{ERB::Util.url_encode(business_account_id.to_s)}/message_templates",
      query: URI.encode_www_form(fields: "name,language,status,category", limit: 100))
    TEMPLATE_PAGES_MAX.times do
      response = get(uri)
      body = parse(response.body)
      status = response.code.to_i
      unless status.between?(200, 299) && body&.dig("data").is_a?(Array)
        return Templates.new(outcome: :error, error: "HTTP #{status}#{" code #{body.dig('error', 'code')}" if body&.dig('error', 'code')}")
      end

      templates.concat(body["data"].select { |template| template.is_a?(Hash) })
      following = body.dig("paging", "next").presence
      return Templates.new(outcome: :ok, templates:) unless following

      uri = URI.parse(following)
      return Templates.new(outcome: :error, error: "unexpected paging host") unless uri.is_a?(URI::HTTPS) && uri.host == HOST
    end
    Templates.new(outcome: :error, error: "more than #{TEMPLATE_PAGES_MAX} pages of templates")
  rescue StandardError => e
    Templates.new(outcome: :error, error: e.class.name)
  end

  private

  def get(uri)
    with_connection(uri.host) do |http|
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{@token}"
      http.request(request)
    end
  end

  def with_connection(host, read_timeout: READ_TIMEOUT)
    http = connection(host, read_timeout:)
    http.start
    yield http
  ensure
    http.finish if http&.started?
  end

  def connection(host = HOST, read_timeout: READ_TIMEOUT)
    http = Net::HTTP.new(host, 443)
    http.use_ssl = true
    http.open_timeout = OPEN_TIMEOUT
    http.read_timeout = read_timeout
    http.write_timeout = read_timeout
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
