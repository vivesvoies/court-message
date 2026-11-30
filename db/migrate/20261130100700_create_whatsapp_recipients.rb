# A person as WhatsApp knows them on one of our lines: agreement and
# reachability belong here, not to contacts, which are per team, because a
# stop must hold for every team on the line. Found by the person's
# business-scoped user id (BSUID, in every webhook) or by their number,
# which WhatsApp may leave out once usernames arrive.
class CreateWhatsappRecipients < ActiveRecord::Migration[8.1]
  def change
    create_table :whatsapp_recipients do |t|
      t.references :phone_line, null: false, foreign_key: true, index: false
      t.string :bsuid
      t.string :phone
      t.string :profile_name
      t.datetime :opted_in_at
      t.string :opt_in_source
      t.references :opted_in_by, foreign_key: { to_table: :users }, null: true
      t.datetime :stopped_at
      t.references :stopped_by, foreign_key: { to_table: :users }, null: true
      t.datetime :last_inbound_at
      t.datetime :unreachable_at
      t.timestamps
    end
    add_index :whatsapp_recipients, [ :phone_line_id, :bsuid ], unique: true, where: "bsuid IS NOT NULL"
    add_index :whatsapp_recipients, [ :phone_line_id, :phone ], unique: true, where: "phone IS NOT NULL"
    add_check_constraint :whatsapp_recipients, "bsuid IS NOT NULL OR phone IS NOT NULL", name: "whatsapp_recipients_identified"
  end
end
