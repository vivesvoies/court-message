# What a message needs to be sent again on another channel, and to be
# found from WhatsApp's webhooks:
# - fields: the modèle's values (date, heure, lieu…), so its text can be
#   rendered again, for the SMS fallback;
# - event_at: the appointment's start, which bounds how long a reminder may
#   wait on WhatsApp;
# - whatsapp_template: the Meta template it went with, if any;
# - provider_message_id: WhatsApp's id (wamid). Inbound, it makes a webhook
#   received twice one message; outbound, the id of the current attempt.
# All nullable, no backfill; indexes built without locking the table.
class AddWhatsappFieldsToMessages < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    change_table :messages, bulk: true do |t|
      t.jsonb :fields
      t.datetime :event_at
      t.bigint :whatsapp_template_id
      t.string :provider_message_id
    end
    add_foreign_key :messages, :whatsapp_templates
    add_index :messages, :whatsapp_template_id, where: "whatsapp_template_id IS NOT NULL", algorithm: :concurrently
    add_index :messages, :provider_message_id, unique: true, where: "provider_message_id IS NOT NULL", algorithm: :concurrently
  end
end
