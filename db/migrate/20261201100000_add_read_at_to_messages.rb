# When the person read one of our WhatsApp messages (Meta's "read"
# status): the bubble then says « Lu ». Not the team's own read/unread,
# which lives on the conversation. Nullable, no backfill.
class AddReadAtToMessages < ActiveRecord::Migration[8.1]
  def change
    # See AddChannelToMessages: never stall the line waiting for the lock.
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    add_column :messages, :read_at, :datetime
  end
end
