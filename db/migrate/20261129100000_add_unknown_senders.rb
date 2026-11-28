class AddUnknownSenders < ActiveRecord::Migration[8.1]
  def change
    add_reference :phone_lines, :inbound_team, foreign_key: { to_table: :teams }, null: true

    change_table :contacts, bulk: true do |t|
      t.string :origin, null: false, default: "agent"
      t.datetime :blocked_at
      t.references :blocked_by, foreign_key: { to_table: :users }, null: true
    end
    # The "Expéditeurs inconnus" list of a team: contacts an SMS created and
    # nobody named yet, not blocked.
    add_index :contacts, :team_id, name: "index_contacts_unidentified_by_team",
      where: "origin = 'inbound' AND (name IS NULL OR name = '') AND blocked_at IS NULL"
  end
end
