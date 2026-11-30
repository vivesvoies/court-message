# Which way an agent's message to a person goes, decided once per message
# when it is sent, and shown beforehand in the composer (« WhatsApp »,
# « SMS · 2 SMS », or why it can't go). In order:
#
# 1. A channel pinned on the message (the agent chose « Envoyer quand
#    même », or SMS took over a WhatsApp send) → that channel.
# 2. The person wrote to us on WhatsApp less than 24 hours ago, and nobody
#    asked us to stop since → WhatsApp, free text.
#    (PR 5 adds here: a reminder modèle, to a person who agreed and whom
#    WhatsApp last reached → WhatsApp template. PR 6: the knock.)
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
    recipient.present? && recipient.free_reply_possible?(@now)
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
