# Outside a transaction, so that writes to messages keep flowing: the
# foreign key is checked under a lock that lets them through, and the
# indexes are built concurrently. Each step can be run again after a failure.
class IndexWhatsappFieldsOfMessages < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    validate_foreign_key :messages, :whatsapp_templates
    add_index :messages, :whatsapp_template_id, where: "whatsapp_template_id IS NOT NULL",
      algorithm: :concurrently, if_not_exists: true
    add_index :messages, :provider_message_id, unique: true, where: "provider_message_id IS NOT NULL",
      algorithm: :concurrently, if_not_exists: true
  end
end
