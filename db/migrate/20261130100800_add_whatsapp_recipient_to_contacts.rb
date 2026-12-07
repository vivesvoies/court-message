# A contact points at the person on the line, where their WhatsApp
# agreement lives. Nullable, no backfill. The foreign key is added
# unchecked, then checked and indexed without blocking writes to contacts.
class AddWhatsappRecipientToContacts < ActiveRecord::Migration[8.1]
  def change
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    add_reference :contacts, :whatsapp_recipient, null: true, index: false
    add_foreign_key :contacts, :whatsapp_recipients, validate: false
  end
end
