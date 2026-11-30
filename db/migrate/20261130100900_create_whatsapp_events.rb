# Every WhatsApp webhook, saved raw before anything else: a crash after the
# save leaves it for the sweep, a bug can be fixed and the event replayed.
# A webhook Meta sends again finds its key taken and is saved once.
class CreateWhatsappEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :whatsapp_events do |t|
      t.jsonb :payload, null: false
      t.string :dedup_key
      t.datetime :received_at, null: false
      t.datetime :processed_at
      t.text :error
      t.timestamps
    end
    add_index :whatsapp_events, :dedup_key, unique: true, where: "dedup_key IS NOT NULL"
    # What the sweep and the health check look for.
    add_index :whatsapp_events, :received_at, where: "processed_at IS NULL", name: "index_whatsapp_events_unprocessed"
  end
end
