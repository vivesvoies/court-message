# When an agent's message started waiting for the person to tap the
# knock (« Lire la réponse »), null once it was released, handed to SMS
# or never held. Nullable, no backfill.
class AddHeldAtToMessages < ActiveRecord::Migration[8.1]
  def change
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    add_column :messages, :held_at, :datetime
  end
end
