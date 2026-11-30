# What a gateway claims (SmsGateway#claim_messages!) is SMS only: rebuilt
# without locking the table, the new index first, then the old one dropped.
class LimitClaimableIndexToSms < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_index :messages, [ :phone_line_id, :created_at ], name: "index_messages_on_unsent_sms_claimable",
      where: "status = 'unsent' AND channel = 'sms'", algorithm: :concurrently, if_not_exists: true
    remove_index :messages, name: "index_messages_on_unsent_claimable", algorithm: :concurrently, if_exists: true
  end

  def down
    add_index :messages, [ :phone_line_id, :created_at ], name: "index_messages_on_unsent_claimable",
      where: "status = 'unsent'", algorithm: :concurrently, if_not_exists: true
    remove_index :messages, name: "index_messages_on_unsent_sms_claimable", algorithm: :concurrently, if_exists: true
  end
end
