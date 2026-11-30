# What super admins must know about WhatsApp to act on it: Meta refused a
# send for a reason no agent can fix, or the month's budget is nearly or
# wholly spent. Raised when nobody can receive it, as SystemMessagesMailer
# does: the caller reports it.
class WhatsappAlertsMailer < ApplicationMailer
  class NoRecipient < StandardError; end

  # kind: "account" (the line's WhatsApp is switched off when `paused`) or
  # "template".
  def refusal(phone_line:, code:, kind:, paused:)
    @line_phone = phone_line&.phone
    @code, @kind, @paused = code, kind.to_s, paused
    subject = paused ? "WhatsApp arrêté sur la ligne #{@line_phone}" : "WhatsApp a refusé un envoi sur la ligne #{@line_phone}"
    mail(to: recipients, subject: "Court-message : #{subject}")
  end

  # level: "warning" at 80 %, "exhausted" at 100 %.
  def budget(phone_line:, spend:, level:)
    @line_phone = phone_line.phone
    @level = level.to_s
    @spent = spend.cents / 100
    @budget = WhatsappSpend.budget_cents / 100
    @month = spend.month
    subject = @level == "exhausted" ? "budget WhatsApp du mois atteint" : "80 % du budget WhatsApp du mois dépensés"
    mail(to: recipients, subject: "Court-message : #{subject} (#{@line_phone})")
  end

  # A template stopped being usable: Meta paused, rejected or disabled
  # it, or files it under another category than utility.
  def template_stopped(template:)
    @template = template
    @lines = PhoneLine.where(whatsapp_business_account_id: template.whatsapp_business_account_id).pluck(:phone)
    mail(to: recipients, subject: "Court-message : le modèle WhatsApp « #{template.name} » n’est plus utilisé")
  end

  private

  def recipients
    emails = User.super_admin_role.where.not(confirmed_at: nil).pluck(:email)
    raise NoRecipient, "no confirmed super admin to tell about WhatsApp" if emails.empty?

    emails
  end
end
