# When a reminder sent as a WhatsApp template stops being worth delivering
# (its time-to-live, from the appointment): the cron hands it to SMS 10
# minutes later if WhatsApp has not delivered it. Nullable, no backfill.
class AddExpiresAtToMessageAttempts < ActiveRecord::Migration[8.1]
  def change
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    add_column :message_attempts, :expires_at, :datetime
  end
end
