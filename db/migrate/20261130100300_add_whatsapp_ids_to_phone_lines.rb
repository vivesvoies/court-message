# A line's WhatsApp side, as Meta names it: the phone number id webhooks
# arrive with, and the WhatsApp Business account it belongs to. Nullable: a
# line without them has no WhatsApp. The test account and production differ
# only by these values.
class AddWhatsappIdsToPhoneLines < ActiveRecord::Migration[8.1]
  def change
    change_table :phone_lines, bulk: true do |t|
      t.string :whatsapp_phone_number_id
      t.string :whatsapp_business_account_id
    end
    add_index :phone_lines, :whatsapp_phone_number_id, unique: true, where: "whatsapp_phone_number_id IS NOT NULL"
  end
end
