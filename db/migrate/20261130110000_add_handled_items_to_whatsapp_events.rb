# Each item of a WhatsApp webhook is applied in its own transaction, which
# also records it here: an event read again (after a crash, or because
# another item failed) skips what is done, and never emails a forwarded
# message twice. A constant default: no rewrite of the table.
#
# received_at, for every event: the health check looks for each line's
# latest webhook, and the purge for events past 30 days. Built without
# blocking the webhooks.
class AddHandledItemsToWhatsappEvents < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :whatsapp_events, :handled_items, :jsonb, default: [], null: false, if_not_exists: true
    add_index :whatsapp_events, :received_at, algorithm: :concurrently, if_not_exists: true
  end
end
