# A contact's « Canal privilégié »: WhatsApp, SMS, or nothing for the
# team's default. Nullable, no backfill: every contact follows its team.
class AddPreferredChannelToContacts < ActiveRecord::Migration[8.1]
  def change
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    add_column :contacts, :preferred_channel, :string
  end
end
