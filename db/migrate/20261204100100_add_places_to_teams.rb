# The places a team's reminders may name (« au Pimms Médiation, 663 rue
# Neper à Nîmes », « par téléphone »): a choice, never free text. A constant
# default: no rewrite and no backfill on PostgreSQL.
class AddPlacesToTeams < ActiveRecord::Migration[8.1]
  def change
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    add_column :teams, :places, :jsonb, null: false, default: []
  end
end
