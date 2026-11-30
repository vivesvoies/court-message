# SMS takes over a WhatsApp message that WhatsApp could not carry: Meta
# refused the send, reported it failed, a wall said no, or the agent chose
# « Envoyer par SMS ». The same bubble goes again, once, by SMS.
#
# One conditional UPDATE does the switch, and on a gateway line it is also
# the hand-off: it gives the message its outbound_uuid, which is what the
# Pi claims. There is no second step to crash in. It matches only while
# the message is still the WhatsApp send of that attempt, not yet delivered
# nor failed:
# - a second `failed` webhook, a sweep replaying a saved event, or two
#   agents clicking « Envoyer par SMS » find zero rows and do nothing;
# - `failed` is not in the list: a message that will fall back never rests
#   there, so « Réessayer » and the fallback can't both send;
# - a `delivered` racing the switch either commits first (nothing matches)
#   or lands later on the WhatsApp attempt, never on the SMS.
#
# A held message (WhatsappKnock) is taken over by its knock's attempt
# only while it is still held: once the person's message released it, the
# words are on their way on WhatsApp, and a late `failed` for the knock, an
# agent's « Envoyer par SMS » or the sweep match nothing. Taking it over
# ends its hold in the same UPDATE, so a release that comes after finds
# nothing either.
#
# An agent's « Envoyer par SMS » under a message resting in `failed` (a
# temporary refusal) matches `failed` only (`statuses`): a « Réessayer »
# that got there first has moved it to `unsent`, and wins.
#
# For a person whose SMS are refused there is no SMS: the message ends
# « Message non distribué » and the conversation is marked unread. Nor for
# a message with a file (a photo, a PDF), which SMS can't carry: it ends
# « Message non distribué » with « Réessayer », never as an SMS.
#
# A line not carried by a gateway (Vonage) needs a second step, the call to
# its API, made after the commit. A crash in between leaves an SMS with
# neither uuid nor submission, which SmsGatewayHealthService reports.
module WhatsappFallback
  TAKEABLE_STATUSES = %w[unsent submitted].freeze

  # Returns :sms when SMS took over, :undelivered when the person's SMS are
  # refused, nil when the message had already moved on. `held: true`
  # matches the message only while it is still held (a take-over decided
  # on a held message without a knock, which a tap may release meanwhile).
  def self.take_over!(message, attempt:, reason:, statuses: TAKEABLE_STATUSES, held: false)
    now = Time.current
    contact = message.conversation.contact
    fallback = { "at" => now.utc.iso8601, "attempt_id" => attempt&.id, "reason" => reason.to_s,
                 "code" => attempt&.error_code }.compact

    outcome = if message.media?
      undeliver(message, attempt, fallback.merge("no_sms" => "media"), now, statuses, held, status: "failed") && :undelivered
    elsif contact.sms_refused?
      undeliver(message, attempt, fallback.merge("sms_refused" => true), now, statuses, held) && :undelivered
    else
      switch_to_sms(message, attempt, fallback, now, statuses, held) && :sms
    end
    return nil unless outcome

    message.reload
    if outcome == :undelivered
      message.conversation.mark_as_unread!
    elsif message.outbound_uuid.nil?
      ActiveRecord.after_all_transactions_commit { OutboundMessagesService.new(message).submit! }
    end
    message.broadcast_replace_later_to(message.conversation)
    outcome
  end

  # A reminder WhatsApp did not deliver, too close to its appointment for
  # an SMS to be of use: it ends « Rappel non remis avant le rendez-vous »
  # (expired), and the conversation is marked unread for an agent to call.
  # The same conditional UPDATE as take_over!: once, and never over a
  # delivery. A late `delivered` still moves it on: it did arrive.
  def self.give_up!(message, attempt:, reason:)
    now = Time.current
    fallback = { "at" => now.utc.iso8601, "attempt_id" => attempt&.id, "reason" => reason.to_s }
    return nil unless undeliver(message, attempt, fallback, now, TAKEABLE_STATUSES, status: "expired")

    message.reload
    message.conversation.mark_as_unread!
    message.broadcast_replace_later_to(message.conversation)
    :expired
  end

  def self.still_whatsapp(message, attempt, statuses, held = false)
    scope = Message.where(id: message.id, channel: "whatsapp", status: statuses)
    scope = scope.held if held
    return scope.held.where(provider_message_id: nil) if attempt&.kind == "knock"

    scope.where("provider_message_id IS NOT DISTINCT FROM ?", attempt&.provider_message_id)
  end

  def self.switch_to_sms(message, attempt, fallback, now, statuses, held = false)
    # The SMS leaves by the line a new SMS of the team would take now: the
    # WhatsApp line's own gateway may be down, and its fallback line up.
    line = PhoneLine.route_for(message.conversation.team)
    gateway = line&.sms_gateway_provider?
    # On a gateway line, the SMS's own submission (its timer and its place
    # among the person's SMS verdicts) starts now, with the uuid the Pi
    # claims. Elsewhere OutboundMessagesService records both.
    submission = gateway ? { "reference" => SecureRandom.uuid, "at" => now.utc.iso8601 } : nil
    info = { "whatsapp_fallback" => fallback, "submission" => submission }.compact
    still_whatsapp(message, attempt, statuses, held).update_all([ <<~SQL.squish, line&.id, info.to_json, now ]) == 1
      phone_line_id = ?, channel = 'sms', channel_pinned = true, provider_message_id = NULL, status = 'unsent', claimed_at = NULL, held_at = NULL,
      outbound_uuid = #{gateway ? 'gen_random_uuid()' : 'NULL'},
      provider_info = (COALESCE(provider_info, '{}'::jsonb) - 'submission') || ?::jsonb,
      updated_at = ?
    SQL
  end

  # `failed` (Réessayer) for a file, which may go once the person writes
  # again; `undeliverable` for a person our SMS don't reach.
  def self.undeliver(message, attempt, fallback, now, statuses, held = false, status: "undeliverable")
    info = { "whatsapp_fallback" => fallback }
    still_whatsapp(message, attempt, statuses, held).update_all([ <<~SQL.squish, status, info.to_json, now ]) == 1
      status = ?::message_status, held_at = NULL, provider_info = COALESCE(provider_info, '{}'::jsonb) || ?::jsonb, updated_at = ?
    SQL
  end
  private_class_method :still_whatsapp, :switch_to_sms, :undeliver
end
