namespace :whatsapp do
  desc "Process the WhatsApp webhooks the request left unprocessed (run from cron)"
  task process_events: :environment do
    results = WhatsappEvent.process_pending!
    puts "whatsapp: #{results[:processed]} event(s) processed, #{results[:left]} left"
  end

  desc "Delete processed WhatsApp webhooks older than 30 days (run from cron)"
  task purge_events: :environment do
    puts "whatsapp: #{WhatsappEvent.purge!} event(s) deleted"
  end

  desc "Fetch the WhatsApp files their job did not fetch (run from cron)"
  task fetch_media: :environment do
    counts = WhatsappMediaFetch.sweep!
    puts "whatsapp: media #{counts.map { |outcome, count| "#{outcome} #{count}" }.join(', ').presence || 'none pending'}"
  end

  desc "Delete files older than 3 months, and files attached to nothing (run from cron)"
  task purge_media: :environment do
    results = MediaRetention.purge!
    puts "media: #{results[:deleted]} file(s) deleted after 3 months, #{results[:orphans]} unattached file(s) deleted"
  end

  desc "Read the WhatsApp templates' status and category from Meta (run from cron)"
  task sync_templates: :environment do
    counts = WhatsappTemplateStatus.sync!
    puts "whatsapp: templates #{counts.map { |outcome, count| "#{outcome} #{count}" }.join(', ').presence || 'unchanged'}"
  end

  desc "Hand to SMS the reminders WhatsApp did not deliver in time (run from cron)"
  task expire_reminders: :environment do
    counts = WhatsappReminderExpiry.run!
    puts "whatsapp: reminders #{counts.map { |outcome, count| "#{outcome} #{count}" }.join(', ').presence || 'none expired'}"
  end

  desc "Send the held messages a tap released, and hand to SMS those whose knock never left (run from cron)"
  task release_held: :environment do
    counts = WhatsappKnock.sweep!
    puts "whatsapp: held messages #{counts.map { |outcome, count| "#{outcome} #{count}" }.join(', ').presence || 'nothing to do'}"
  end

  # Scalingo allows 5 cron tasks per app: the WhatsApp ones run grouped. Each
  # step runs even if the one before it fails, and the first failure is raised
  # at the end so the run still shows as failed.
  def self.run_steps(*names)
    failures = names.filter_map do |name|
      Rake::Task["whatsapp:#{name}"].invoke
      nil
    rescue StandardError => e
      Sentry.capture_exception(e)
      e
    end
    raise failures.first if failures.any?
  end

  # The events first: a `delivered` waiting there must land before a
  # reminder is handed to SMS, and a tap before held messages are looked at.
  desc "Every 10 minutes: process pending webhook events, sync templates, expire reminders, release held messages, fetch pending media"
  task every_ten_minutes: :environment do
    run_steps(:process_events, :sync_templates, :expire_reminders, :release_held, :fetch_media)
  end

  desc "Every night: purge processed events, then media older than 3 months"
  task nightly: :environment do
    run_steps(:purge_events, :purge_media)
  end
end
