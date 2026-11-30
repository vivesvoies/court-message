# The channel is on the message, not the conversation: one thread per
# person, each message saying which way it went or came. Constant defaults:
# no rewrite and no backfill on PostgreSQL, every existing message is an SMS.
class AddChannelToMessages < ActiveRecord::Migration[8.1]
  def change
    # ADD COLUMN waits for an exclusive lock on messages, and every query
    # behind it waits too (gateway claims, inbound SMS): give up after 5 s
    # rather than stall the line; the deploy fails and is run again.
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    change_table :messages, bulk: true do |t|
      t.string :channel, null: false, default: "sms"
      t.boolean :channel_pinned, null: false, default: false
    end
  end
end
