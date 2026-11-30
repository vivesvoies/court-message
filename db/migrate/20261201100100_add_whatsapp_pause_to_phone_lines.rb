# Meta refused a send for a reason that holds for every message of the
# line (token revoked, account restricted, payment refused): WhatsApp is
# switched off on the line until a super admin clears it in Avo, and
# messages go by SMS meanwhile. The reason keeps Meta's code for support.
class AddWhatsappPauseToPhoneLines < ActiveRecord::Migration[8.1]
  def change
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    change_table :phone_lines, bulk: true do |t|
      t.datetime :whatsapp_paused_at
      t.string :whatsapp_paused_reason
    end
  end
end
