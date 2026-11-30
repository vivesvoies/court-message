# The channel is on the message, not the conversation: one thread per
# person, each message saying which way it went or came. Constant defaults:
# no rewrite and no backfill on PostgreSQL, every existing message is an SMS.
class AddChannelToMessages < ActiveRecord::Migration[8.1]
  def change
    change_table :messages, bulk: true do |t|
      t.string :channel, null: false, default: "sms"
      t.boolean :channel_pinned, null: false, default: false
    end
  end
end
