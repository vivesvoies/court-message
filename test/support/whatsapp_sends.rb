require_relative "whatsapp_webhooks"

# Sending on WhatsApp without Meta: a client that answers as told, records
# what it was asked, and can run something while "Meta" holds the request
# (a webhook, a stop, a second click).
module WhatsappSends
  include WhatsappWebhooks

  class FakeClient
    attr_reader :calls, :uploads
    # What Meta answers to a file's upload (WhatsappClient#upload_media).
    attr_accessor :upload_answer

    def initialize(*answers, &during)
      @answers = answers
      @during = during
      @calls = []
      @uploads = []
      @upload_answer = WhatsappClient::Answer.new(outcome: :accepted, media_id: "media.uploaded", http_status: 200)
    end

    def upload_media(phone_number_id:, io:, content_type:, filename:)
      @uploads << { phone_number_id:, bytes: io.read, content_type:, filename: }
      @upload_answer
    end

    def send_message(phone_number_id:, payload:)
      @calls << { phone_number_id:, payload: }
      @during&.call(payload)
      answer = @answers.shift || :accepted
      answer.is_a?(WhatsappClient::Answer) ? answer : WhatsappSends.answer(answer)
    end
  end

  def self.answer(kind, code: nil, wamid: "wamid.#{SecureRandom.hex(8)}")
    case kind
    when :accepted then WhatsappClient::Answer.new(outcome: :accepted, wamid:, http_status: 200)
    when :undetermined then WhatsappClient::Answer.new(outcome: :undetermined, error_title: "Net::ReadTimeout")
    when :not_sent then WhatsappClient::Answer.new(outcome: :not_sent, error_title: "Errno::ECONNREFUSED")
    when :refused then WhatsappClient::Answer.new(outcome: :refused, http_status: 400, error_code: code.to_s, error_title: "refused")
    end
  end

  def meta_refuses(code) = WhatsappSends.answer(:refused, code:)

  # A team whose line has WhatsApp, a contact who wrote `wrote` ago (nil:
  # never), and their conversation. Returns the conversation.
  def whatsapp_conversation(wrote: 1.hour.ago, line: nil, sms_refused: false)
    @line = line || whatsapp_line
    team = create(:team, phone_line: @line)
    @recipient = create(:whatsapp_recipient, phone_line: @line, phone: "+33639980041", last_inbound_at: wrote,
      opted_in_at: wrote, opt_in_source: wrote && "message")
    @contact = create(:contact, team:, phone: "+33639980041", whatsapp_recipient: @recipient,
      sms_refused_at: (Time.current if sms_refused))
    @contact.find_or_create_conversation!
  end

  # An agent's message, routed and saved as MessagesController does.
  def agent_message(conversation, content: "Bonjour, votre dossier est prêt.", sms_anyway: false)
    message = Message.new(conversation:, content:, sender: create(:user, teams: [ conversation.team ]), status: :unsent)
    route = ChannelRouting.new(message, sms_anyway:).decide
    message.channel = route.channel
    message.channel_pinned = route.pinned
    message.phone_line = route.phone_line if route.whatsapp?
    message.save!
    message
  end
end
