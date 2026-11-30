class SystemMessagesMailer < ApplicationMailer
  # An inbound message that belongs in no conversation: an SMS from a number
  # that is not a person (voicemail notices, operators), or a message nobody
  # is set to receive (a line without a reception team, a WhatsApp sender
  # who shows no number). Nobody to send it to: raised rather than skipped,
  # so the provider is not told the message was taken care of. It keeps
  # retrying and Sentry reports it.
  class NoRecipient < StandardError; end

  def inbound(sender:, text:, reason:, line_phone:, received_at:, channel: "sms")
    @sender, @text, @reason, @line_phone = sender, text, reason, line_phone
    @whatsapp = channel.to_s == "whatsapp"
    @received_at = Time.zone.parse(received_at.to_s) if received_at.present?
    recipients = User.super_admin_role.where.not(confirmed_at: nil).pluck(:email)
    raise NoRecipient, "no confirmed super admin to forward an inbound message to" if recipients.empty?

    kind = @whatsapp ? "Message WhatsApp" : "SMS"
    mail(to: recipients, subject: "Court-message : #{kind} de #{sender} reçu sur #{line_phone || 'une ligne inconnue'}")
  end
end
