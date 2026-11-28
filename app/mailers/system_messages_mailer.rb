class SystemMessagesMailer < ApplicationMailer
  # An SMS that belongs in no conversation: from a number that is not a
  # person (voicemail notices, operators), or that nobody is set to receive.
  def inbound(sender:, text:, reason:, line_phone:, received_at:)
    @sender, @text, @reason, @line_phone, @received_at = sender, text, reason, line_phone, received_at
    recipients = User.super_admin_role.where.not(confirmed_at: nil).pluck(:email)
    return if recipients.empty?

    mail(to: recipients, subject: "Court-message : SMS de #{sender} reçu sur #{line_phone || 'une ligne inconnue'}")
  end
end
