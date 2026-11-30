# A contact points at the person on the line, where their WhatsApp
# agreement lives. Nullable, no backfill; the index is built without
# locking the table.
class AddWhatsappRecipientToContacts < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_reference :contacts, :whatsapp_recipient, null: true, index: false
    add_foreign_key :contacts, :whatsapp_recipients
    add_index :contacts, :whatsapp_recipient_id, where: "whatsapp_recipient_id IS NOT NULL", algorithm: :concurrently
  end
end
