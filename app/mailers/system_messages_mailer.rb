class SystemMessagesMailer < ApplicationMailer
  # An SMS that belongs in no conversation: from a number that is not a
  # person (voicemail notices, operators), or that nobody is set to receive.
  # Nobody to send it to: raised rather than skipped, so the provider is not
  # told the SMS was taken care of. It keeps retrying and Sentry reports it.
  class NoRecipient < StandardError; end

  def inbound(sender:, text:, reason:, line_phone:, received_at:)
    @sender, @text, @reason, @line_phone = sender, text, reason, line_phone
    @received_at = Time.zone.parse(received_at.to_s) if received_at.present?
    recipients = User.super_admin_role.where.not(confirmed_at: nil).pluck(:email)
    raise NoRecipient, "no confirmed super admin to forward an inbound SMS to" if recipients.empty?

    mail(to: recipients, subject: "Court-message : SMS de #{sender} reçu sur #{line_phone || 'une ligne inconnue'}")
  end
end
