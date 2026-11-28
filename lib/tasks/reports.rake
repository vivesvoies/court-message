namespace :reports do
  desc "Email the week's delivery report to super admins (run from cron on Monday mornings)"
  task weekly: :environment do
    # Now, in the request-less rake process: deliver_later would die with it.
    ReportsMailer.weekly(WeeklyDeliveryReport.new).deliver_now
  end
end
