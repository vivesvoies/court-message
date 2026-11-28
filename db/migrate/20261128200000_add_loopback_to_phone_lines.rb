class AddLoopbackToPhoneLines < ActiveRecord::Migration[8.1]
  def change
    change_table :phone_lines, bulk: true do |t|
      t.boolean :loopback_enabled, null: false, default: false
      t.string :loopback_code
      t.datetime :loopback_requested_at
      t.datetime :loopback_confirmed_at
    end
  end
end
