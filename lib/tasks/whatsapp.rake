namespace :whatsapp do
  desc "Process the WhatsApp webhooks the request left unprocessed (run from cron)"
  task process_events: :environment do
    results = WhatsappEvent.process_pending!
    puts "whatsapp: #{results[:processed]} event(s) processed, #{results[:left]} left"
  end
end
