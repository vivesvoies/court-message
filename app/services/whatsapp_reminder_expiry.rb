# Reminders sent as a WhatsApp template that WhatsApp has not delivered by
# the end of their time-to-live (the attempt's expires_at, set from the
# appointment): Meta drops them without a word, so our clock decides. Run
# every 10 minutes (`whatsapp:expire_reminders`, in the grouped
# `whatsapp:every_ten_minutes`), 10 minutes after the time-to-live, which
# leaves late webhooks time to land:
#
# - SMS takes over, once (WhatsappFallback.take_over!), and the person is
#   marked unreachable on WhatsApp: their next reminders go by SMS until
#   they write or a delivery comes;
# - a person our SMS don't reach: « Message non distribué », the
#   conversation unread (take_over! too);
# - an appointment less than 15 minutes away: no SMS any more, « Rappel non
#   remis avant le rendez-vous », the conversation unread
#   (WhatsappFallback.give_up!).
#
# What can go wrong, and what then:
# - a crash halfway, or two runs at once: each message is switched by one
#   conditional UPDATE that matches once; the next run finds it done;
# - a `delivered` webhook racing the run: it commits first (the message is
#   delivered, nothing matches) or lands on the WhatsApp attempt after the
#   SMS, and the bubble says « Arrivé aussi sur WhatsApp à 10 h 40 »: a
#   duplicate across channels, tolerated for reminders (decision 1);
# - a send whose answer was lost (attempt pending) is treated alike: SMS
#   takes over the reminder, never WhatsApp again.
module WhatsappReminderExpiry
  # Late webhooks still land in this time.
  GRACE = 10.minutes
  # No SMS later than this before the appointment.
  LAST_FALLBACK_BEFORE = 15.minutes
  # Older attempts were dealt with long ago (or the cron was down a day).
  LOOKBACK = 2.days
  OPEN_ATTEMPT_STATUSES = %w[pending accepted sent].freeze

  # Returns counts by outcome (:sms, :undelivered, :expired).
  def self.run!(now: Time.current)
    counts = Hash.new(0)
    due(now).find_each do |attempt|
      outcome = settle(attempt, now)
      counts[outcome] += 1 if outcome
    rescue StandardError => e
      counts[:failed] += 1
      WhatsappWebhook.report_quietly(e, message_attempt_id: attempt.id)
    end
    counts
  end

  def self.due(now)
    MessageAttempt.where(kind: "template", status: OPEN_ATTEMPT_STATUSES, created_at: (now - LOOKBACK)..)
      .where(expires_at: ..(now - GRACE))
      .joins(:message).merge(Message.whatsapp_channel.where(status: WhatsappFallback::TAKEABLE_STATUSES))
      .includes(message: { conversation: :contact })
  end

  # Locks in WhatsApp's order: the attempt (a status webhook takes it
  # first), then the person, then the message (in take_over!'s UPDATE).
  def self.settle(attempt, now)
    Message.transaction do
      attempt.lock!
      next nil unless OPEN_ATTEMPT_STATUSES.include?(attempt.status)

      message = attempt.message
      if message.event_at && message.event_at - LAST_FALLBACK_BEFORE <= now
        outcome = WhatsappFallback.give_up!(message, attempt:, reason: :too_late)
        settle_lost_answer(attempt) if outcome
        next outcome
      end

      recipient = WhatsappRecipient.for_contact(message.conversation.contact, message.phone_line)
      recipient&.lock!
      outcome = WhatsappFallback.take_over!(message, attempt:, reason: :expired)
      if outcome
        mark_unreachable(recipient, attempt, now) if recipient
        settle_lost_answer(attempt)
      end
      outcome
    end
  end

  # A send whose answer was lost is settled here, as an agent's
  # « Réessayer » settles it: nothing waits on it any more, and a late
  # webhook still lands on it.
  def self.settle_lost_answer(attempt)
    attempt.update!(status: "abandoned") if attempt.pending?
  end

  # Unless the person wrote, or a send reached them, since this one left.
  def self.mark_unreachable(recipient, attempt, now)
    return if recipient.last_inbound_at && recipient.last_inbound_at >= attempt.created_at
    return if recipient.unreachable_at && recipient.unreachable_at >= attempt.created_at

    recipient.update!(unreachable_at: now)
  end
  private_class_method :due, :settle, :settle_lost_answer, :mark_unreachable
end
