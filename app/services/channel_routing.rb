# Which way an agent's message to a person goes, decided once per message
# when it is sent, and shown beforehand in the composer (« WhatsApp »,
# « SMS · 2 SMS », or why it can't go). In order:
#
# 1. A channel pinned on the message (the agent chose « Envoyer quand
#    même », or SMS took over a WhatsApp send) → that channel.
# 2. The person wrote to us on WhatsApp less than 24 hours ago → WhatsApp,
#    free text: we answer where they wrote, whatever their « Canal
#    privilégié ».
#    Outside the window, only a person we start with on WhatsApp
#    (`starts_on_whatsapp?`: their channel, or their team's, is WhatsApp,
#    and WhatsApp has not found their number without it) will get a
#    WhatsApp template: the reminders, then the knock. Until those come,
#    free text outside the window goes as in 3.
# 3. Otherwise → SMS, unless our SMS are known not to reach the person
#    (Contact#sms_refused?): then nothing goes by default, and the agent
#    may still send it by SMS (`sms_anyway`).
#
# A message with a file (a photo, a PDF) goes on WhatsApp in the window, or
# nowhere: SMS can't carry it, whatever the agent asks.
#
# A decision with no channel is `blocked?`: the message is not sent.
class ChannelRouting
  Decision = Struct.new(:channel, :kind, :phone_line, :pinned, :reason, keyword_init: true) do
    def whatsapp? = channel == "whatsapp"
    def sms? = channel == "sms"
    def blocked? = channel.nil?
  end

  def initialize(message, sms_anyway: false, now: Time.current)
    @message = message
    @sms_anyway = sms_anyway
    @now = now
  end

  def decide
    return media if @message.media?
    return pinned if @message.channel_pinned?
    return Decision.new(channel: "whatsapp", kind: "text", phone_line: whatsapp_line, pinned: false, reason: :window_open) if free_reply?
    if contact&.sms_refused?
      return @sms_anyway ? Decision.new(channel: "sms", pinned: true, reason: :sms_anyway) : Decision.new(channel: nil, reason: :sms_refused)
    end

    Decision.new(channel: "sms", pinned: false, reason: :default)
  end

  # Whether we write first to the person on WhatsApp, outside a window they
  # opened: their « Canal privilégié » (or their team's « Canal par
  # défaut ») is WhatsApp, the team's line can send on WhatsApp, and
  # WhatsApp has not refused their number since (`unreachable_at`, set when
  # Meta answers that the number has no WhatsApp, and SMS then takes over).
  # The hook for the reminder templates and the knock; free text does not
  # use it. WhatsappProvider's wall checks the channel again when a paid
  # send leaves, but not `unreachable_at`: route paid sends through here.
  def starts_on_whatsapp?
    contact.present? && contact.channel == "whatsapp" && whatsapp_line.present? && !recipient&.unreachable?
  end

  # The person as WhatsApp knows them on the team's line, if anyone.
  def recipient
    return @recipient if defined?(@recipient)

    @recipient = WhatsappRecipient.for_contact(contact, whatsapp_line)
  end

  def whatsapp_line
    return @whatsapp_line if defined?(@whatsapp_line)

    @whatsapp_line = PhoneLine.whatsapp_line_for(@message.conversation&.team)
  end

  private

  def contact = @message.conversation&.contact

  def free_reply?
    recipient.present? && recipient.window_open?(@now)
  end

  # A file's message stays on WhatsApp, pinned or not, and only while the
  # window is open (the line it already has, on « Réessayer »).
  def media
    return Decision.new(channel: nil, reason: :media_needs_whatsapp) unless free_reply?

    line = @message.whatsapp_channel? && @message.phone_line ? @message.phone_line : whatsapp_line
    Decision.new(channel: "whatsapp", kind: "media", phone_line: line, pinned: @message.channel_pinned?, reason: :window_open)
  end

  def pinned
    if @message.whatsapp_channel?
      Decision.new(channel: "whatsapp", kind: "text", phone_line: @message.phone_line, pinned: true, reason: :pinned)
    else
      Decision.new(channel: "sms", pinned: true, reason: :pinned)
    end
  end
end
