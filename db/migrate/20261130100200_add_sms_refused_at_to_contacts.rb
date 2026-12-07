# When the network refused two SMS in a row to this contact (see
# Contact#recheck_sms_refusal!). Nullable, no backfill: it starts counting
# from the next delivery report.
class AddSmsRefusedAtToContacts < ActiveRecord::Migration[8.1]
  def change
    add_column :contacts, :sms_refused_at, :datetime
  end
end
