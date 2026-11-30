# Which way an agent's message to a person goes, decided once per message
# when it is sent, and shown beforehand in the composer (« WhatsApp »,
# « SMS · 2 SMS », or why it can't go). In order:
#
# 1. A channel pinned on the message (the agent chose « Envoyer quand
#    même », or SMS took over a WhatsApp send) → that channel.
# 2. The person wrote to us on WhatsApp less than 24 hours ago → WhatsApp,
#    free: we answer where they wrote, whatever their « Canal
#    privilégié ». A reminder goes as a free message with its reply
#    buttons (`interactive`).
# 3. A reminder, and we start with the person on WhatsApp
#    (`starts_on_whatsapp?`: their channel, or their team's, is WhatsApp,
#    and WhatsApp has not found their number without it) → the modèle's
#    WhatsApp template, if Meta lets us use it (approved, utility), paid
#    sends are on and the month's budget is not spent, and the appointment
#    leaves time for WhatsApp to deliver (`reminder_ttl`, 10 minutes at
#    least; a person our SMS don't reach gets WhatsApp with whatever time
#    is left). WhatsappProvider checks the walls again when it sends (the
#    budget, 3 paid sends per person in 24 hours, the time left): a wall
#    then hands the message to SMS at once.
#    Free text the agent chose to send « par WhatsApp » (`knock`), for a
#    person we start with on WhatsApp, with a knock Meta lets us use, paid
#    sends on and the budget not spent → held behind a knock
#    (WhatsappKnock): the words go once the person taps. Otherwise as in 4.
# 4. Otherwise → SMS, unless our SMS are known not to reach the person
#    (Contact#sms_refused?): then nothing goes by default, and the agent
#    may still send it by SMS (`sms_anyway`). A reminder that could not
#    take its template says so (`:reminder_unavailable`).
#
# A message with a file (a photo, a PDF) goes on WhatsApp in the window, or
# nowhere: SMS can't carry it, whatever the agent asks.
#
# A decision with no channel is `blocked?`: the message is not sent.
class ChannelRouting
  # `whatsapp_template` and `ttl` (seconds) for a reminder that opens the
  # conversation with its template.
  Decision = Struct.new(:channel, :kind, :phone_line, :pinned, :reason, :whatsapp_template, :ttl, keyword_init: true) do
    def whatsapp? = channel == "whatsapp"
    def sms? = channel == "sms"
    def blocked? = channel.nil?
    def template? = kind == "template"
    def knock? = kind == "knock"
  end

  # How long a reminder may wait on WhatsApp: until 45 minutes before the
  # appointment, 2 hours at most. Under 10 minutes, it goes by SMS at once.
  REMINDER_TTL_MAX = 2.hours
  REMINDER_TTL_MARGIN = 45.minutes
  REMINDER_TTL_MIN = 10.minutes
  # Meta's shortest time-to-live for a utility template: for a person our
  # SMS don't reach, WhatsApp is worth trying with less than 10 minutes.
  META_TTL_MIN = 30.seconds

  # Seconds a reminder for an appointment at `event_at` may wait on
  # WhatsApp if it leaves `now` (negative once too late).
  def self.reminder_ttl(event_at, now = Time.current)
    [ REMINDER_TTL_MAX, event_at - now - REMINDER_TTL_MARGIN ].min.to_i
  end

  # Whether a reminder leaving `now` may still go on WhatsApp: 10 minutes
  # left, or, for a person our SMS don't reach, Meta's minimum.
  def self.reminder_time_left?(ttl, sms_refused:)
    ttl >= REMINDER_TTL_MIN || (sms_refused && ttl >= META_TTL_MIN)
  end

  def initialize(message, sms_anyway: false, knock: false, now: Time.current)
    @message = message
    @sms_anyway = sms_anyway
    @knock = knock
    @now = now
  end

  def decide
    return media if @message.media?
    return pinned if @message.channel_pinned?
    return Decision.new(channel: "whatsapp", kind: free_kind, phone_line: whatsapp_line, pinned: false, reason: :window_open) if free_reply?

    reminder = reminder_template if @message.reminder?
    return reminder if reminder
    return knock if @knock && !@message.reminder? && knock_available?

    if contact&.sms_refused?
      return Decision.new(channel: "sms", pinned: true, reason: :sms_anyway) if @sms_anyway

      return Decision.new(channel: nil, reason: @reminder_unavailable ? :reminder_unavailable : :sms_refused)
    end

    Decision.new(channel: "sms", pinned: false, reason: @reminder_unavailable ? :reminder_unavailable : :default)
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

  # Whether the agent's free words may wait behind a knock: the window is
  # closed, we start with the person on WhatsApp, Meta lets us use a knock
  # (approved, utility), paid sends are on and the month's budget is not
  # spent. WhatsappProvider checks the walls again when the knock leaves.
  def knock_available?
    !free_reply? && starts_on_whatsapp? && knock_template.present? && !WhatsappSpend.paid_sends_off? && !budget_spent?
  end

  def knock_template
    return @knock_template if defined?(@knock_template)

    @knock_template = WhatsappKnock.template_for(whatsapp_line)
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

  # Inside the window, a reminder carries its reply buttons.
  def free_kind
    @message.team_template&.reply_buttons.present? ? "interactive" : "text"
  end

  # Rule 3, or nil. `@reminder_unavailable` says why it fell to SMS when
  # the person would have had it on WhatsApp: the template is not usable,
  # paid sends are off, or the month's budget is spent.
  def reminder_template
    return nil unless starts_on_whatsapp?

    template = WhatsappTemplate.usable_for(whatsapp_line, @message.team_template.key, language: TeamTemplate::LANGUAGE)
    if template.nil? || WhatsappSpend.paid_sends_off? || budget_spent?
      @reminder_unavailable = true
      return nil
    end

    ttl = self.class.reminder_ttl(@message.event_at, @now)
    return nil unless self.class.reminder_time_left?(ttl, sms_refused: contact.sms_refused?)

    Decision.new(channel: "whatsapp", kind: "template", phone_line: whatsapp_line, pinned: false, reason: :reminder,
      whatsapp_template: template, ttl:)
  end

  def knock
    Decision.new(channel: "whatsapp", kind: "knock", phone_line: whatsapp_line, pinned: true, reason: :knock,
      whatsapp_template: knock_template)
  end

  # Read without a lock, to announce it: WhatsappProvider reserves on the
  # locked row when it sends.
  def budget_spent?
    spend = WhatsappSpend.find_by(phone_line: whatsapp_line, month: WhatsappSpend.month_of(@now))
    spend.present? && spend.cents + WhatsappSpend::PAID_SEND_CENTS > WhatsappSpend.budget_cents
  end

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
