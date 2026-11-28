class ReportsMailer < ApplicationMailer
  # The week's delivery report, to every super admin.
  def weekly(report)
    @report = report
    recipients = User.super_admin_role.where.not(confirmed_at: nil).pluck(:email)
    return if recipients.empty?

    mail(to: recipients, subject: "Court-message : envois de la semaine du #{I18n.l(report.from.to_date, format: :long)}")
  end
end
