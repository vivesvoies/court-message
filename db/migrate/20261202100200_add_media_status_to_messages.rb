# Where a message's file stands (WhatsApp photos, voice notes, PDF): null
# for a message without one; pending, attached, refused, failed or deleted
# otherwise (see Message::MEDIA_STATUSES). The row is the truth the fetch
# job and the cron sweep work from. Nullable, no default, no backfill.
class AddMediaStatusToMessages < ActiveRecord::Migration[8.1]
  def change
    # See AddChannelToMessages: never stall the line waiting for the lock.
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    add_column :messages, :media_status, :string
  end
end
