# The channel a team starts on with a person who has no preference of
# their own: « SMS » for every existing team, as today. A constant default:
# no rewrite and no backfill on PostgreSQL.
class AddDefaultChannelToTeams < ActiveRecord::Migration[8.1]
  def change
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    add_column :teams, :default_channel, :string, null: false, default: "sms"
  end
end
