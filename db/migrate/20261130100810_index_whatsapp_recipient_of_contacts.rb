# Outside a transaction: see IndexWhatsappFieldsOfMessages.
class IndexWhatsappRecipientOfContacts < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    validate_foreign_key :contacts, :whatsapp_recipients
    add_index :contacts, :whatsapp_recipient_id, where: "whatsapp_recipient_id IS NOT NULL",
      algorithm: :concurrently, if_not_exists: true
  end
end
