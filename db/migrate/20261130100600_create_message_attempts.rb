# One row per submission of a message to a provider (WhatsApp for now; SMS
# attempts stay in messages.provider_info). Statuses land on the attempt
# they belong to, even after the message fell back to SMS, and money is
# counted here. A pending attempt (inserted, the provider's answer not yet
# recorded) is the lock against sending twice: at most one per message.
class CreateMessageAttempts < ActiveRecord::Migration[8.1]
  def change
    create_table :message_attempts do |t|
      t.references :message, null: false, foreign_key: true
      t.string :channel, null: false
      t.string :kind, null: false
      t.uuid :reference, null: false, default: -> { "gen_random_uuid()" }
      t.string :provider_message_id
      t.string :status, null: false, default: "pending"
      t.string :error_code
      t.jsonb :error_details
      t.string :billing_category
      t.boolean :billable
      t.decimal :price_cents, precision: 10, scale: 4
      t.timestamps
    end
    add_index :message_attempts, :reference, unique: true
    add_index :message_attempts, :provider_message_id, unique: true, where: "provider_message_id IS NOT NULL"
    add_index :message_attempts, :message_id, unique: true, where: "status = 'pending'",
      name: "index_message_attempts_one_pending_per_message"
  end
end
