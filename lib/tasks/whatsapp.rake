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

  desc "Every 10 minutes: process pending webhook events, then fetch pending media"
  task every_ten_minutes: :environment do
    run_steps(:process_events, :fetch_media)
  end

  desc "Every night: purge processed events, then media older than 3 months"
  task nightly: :environment do
    run_steps(:purge_events, :purge_media)
  end
end
