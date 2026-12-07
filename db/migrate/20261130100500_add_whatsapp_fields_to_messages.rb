# What a message needs to be sent again on another channel, and to be
# found from WhatsApp's webhooks:
# - fields: the modèle's values (date, heure, lieu…), so its text can be
#   rendered again, for the SMS fallback;
# - event_at: the appointment's start, which bounds how long a reminder may
#   wait on WhatsApp;
# - whatsapp_template: the Meta template it went with, if any;
# - provider_message_id: WhatsApp's id (wamid). Inbound, it makes a webhook
#   received twice one message; outbound, the id of the current attempt.
# All nullable, no backfill. The foreign key is added unchecked here, in a
# short transaction; it is checked, and the indexes built, without blocking
# writes in the next migration.
class AddWhatsappFieldsToMessages < ActiveRecord::Migration[8.1]
  def change
    # See AddChannelToMessages: never stall the line waiting for the lock.
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    change_table :messages, bulk: true do |t|
      t.jsonb :fields
      t.datetime :event_at
      t.bigint :whatsapp_template_id
      t.string :provider_message_id
    end
    add_foreign_key :messages, :whatsapp_templates, validate: false
  end
end
