# What a line spent at Meta in a month (Europe/Paris), counted by us when
# each paid send is reserved, before the call: the budget's counter, locked
# FOR UPDATE so two sends can't both slip under the limit. One row per line
# and month. Free replies inside the window cost nothing and are not
# counted here.
class CreateWhatsappSpends < ActiveRecord::Migration[8.1]
  def change
    # The foreign key locks phone_lines, which gateway heartbeats write to:
    # give up after 5 s rather than stall the line.
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    create_table :whatsapp_spends do |t|
      t.references :phone_line, null: false, foreign_key: true, index: false
      t.date :month, null: false
      t.decimal :cents, precision: 12, scale: 4, null: false, default: 0
      t.integer :paid_count, null: false, default: 0
      t.datetime :warned_at
      t.datetime :exhausted_at
      t.timestamps
    end
    add_index :whatsapp_spends, %i[phone_line_id month], unique: true
  end
end
