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
end
