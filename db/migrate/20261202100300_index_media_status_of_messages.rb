# The sweep, the health check and the retention task look for messages by
# their file's status and age. Built concurrently, outside a transaction,
# so that writes to messages keep flowing; it can be run again after a
# failure.
class IndexMediaStatusOfMessages < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :messages, [ :media_status, :created_at ], where: "media_status IS NOT NULL",
      algorithm: :concurrently, if_not_exists: true
  end
end
