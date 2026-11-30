# Outside a transaction: see IndexWhatsappFieldsOfMessages. Held messages
# are few: the release, the sweep and the health check read only them.
class IndexHeldAtOfMessages < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :messages, :held_at, where: "held_at IS NOT NULL", algorithm: :concurrently, if_not_exists: true
  end
end
