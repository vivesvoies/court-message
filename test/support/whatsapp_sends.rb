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
    @recipient = create(:whatsapp_recipient, phone_line: @line, phone: "+33639980041", last_inbound_at: wrote)
    @contact = create(:contact, team:, phone: "+33639980041", whatsapp_recipient: @recipient,
      sms_refused_at: (Time.current if sms_refused))
    @contact.find_or_create_conversation!
  end

  REMINDER_PLACE = "au Pimms Médiation, 663 rue Neper à Nîmes".freeze

  # A WhatsApp conversation whose team has the « Rappel de rendez-vous »
  # modèle, backed by an approved utility template on the line's account,
  # and whose person we start with on WhatsApp. Returns the conversation.
  def reminder_conversation(wrote: nil, template_status: "approved", **options)
    conversation = whatsapp_conversation(wrote:, **options)
    @line.update!(whatsapp_business_account_id: "102290129340398")
    team = conversation.team
    team.update!(places: [ REMINDER_PLACE ], default_channel: "whatsapp")
    @agent = create(:user, name: "Camille Durand", teams: [ team ])
    @team_template = create(:team_template, team:)
    @whatsapp_template = WhatsappTemplate.find_by(whatsapp_business_account_id: "102290129340398", name: "rappel_rdv") ||
      create(:whatsapp_template, name: "rappel_rdv", template_key: "rappel_rdv", status: template_status)
    Conversation.find(conversation.id)
  end

  # A reminder for an appointment at `at`, routed and saved as
  # MessagesController does (not saved when nothing may go). The route is
  # kept in @route.
  def reminder_message(conversation, at: 3.hours.from_now, sms_anyway: false)
    filled = @team_template.fill({ "date" => at.to_date.iso8601, "heure" => at.strftime("%H:%M"),
                                   "conseiller" => "Camille", "lieu" => REMINDER_PLACE }, now: Time.current - 1.minute)
    raise "invalid reminder: #{filled.errors.inspect}" unless filled.valid?

    message = Message.new(conversation: Conversation.find(conversation.id), sender: @agent, status: :unsent, team_template: @team_template,
      content: filled.content, fields: filled.words, event_at: filled.event_at)
    @route = ChannelRouting.new(message, sms_anyway:).decide
    return message if @route.blocked?

    message.channel = @route.channel
    message.channel_pinned = @route.pinned
    message.phone_line = @route.phone_line if @route.whatsapp?
    message.whatsapp_template = @route.whatsapp_template
    message.save!
    message
  end

  # A WhatsApp conversation whose person we start with on WhatsApp, the
  # window closed, with the knock `reponse_en_attente` approved as utility
  # on the line's account (`knock_status`, `knock_category` to change it).
  # Returns the conversation.
  def knock_conversation(wrote: nil, knock_status: "approved", knock_category: "utility", **options)
    conversation = whatsapp_conversation(wrote:, **options)
    @line.update!(whatsapp_business_account_id: "102290129340398")
    conversation.team.update!(default_channel: "whatsapp")
    @knock_template = create(:whatsapp_template, name: "reponse_en_attente", template_key: nil,
      status: knock_status, category: knock_category)
    Conversation.find(conversation.id)
  end

  # An agent's free words « par WhatsApp », routed and saved as
  # MessagesController does: held behind a knock when one may go, else as
  # routed. The route is kept in @route.
  def held_message(conversation, content: "Votre dossier CAF est complet, vous pouvez venir le déposer.", subject: "vos démarches")
    message = Message.new(conversation: Conversation.find(conversation.id), content:, status: :unsent,
      sender: @agent ||= create(:user, name: "Camille Durand", teams: [ conversation.team ]))
    @route = ChannelRouting.new(message, knock: true).decide
    message.channel = @route.channel
    message.channel_pinned = @route.pinned
    message.phone_line = @route.phone_line if @route.whatsapp?
    message.whatsapp_template = @route.whatsapp_template
    WhatsappKnock.hold(message, template: @route.whatsapp_template, subject:) if @route.knock?
    message.save!
    message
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
