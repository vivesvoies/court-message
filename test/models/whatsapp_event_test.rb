# == Schema Information
#
# Table name: whatsapp_events
#
#  id           :bigint           not null, primary key
#  dedup_key    :string
#  error        :text
#  payload      :jsonb            not null
#  processed_at :datetime
#  received_at  :datetime         not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#
# Indexes
#
#  index_whatsapp_events_on_dedup_key  (dedup_key) UNIQUE WHERE (dedup_key IS NOT NULL)
#  index_whatsapp_events_unprocessed   (received_at) WHERE (processed_at IS NULL)
#
require "test_helper"

class WhatsappEventTest < ActiveSupport::TestCase
  PAYLOAD = { "object" => "whatsapp_business_account", "entry" => [ { "id" => "1", "changes" => [] } ] }.freeze

  test "saves a webhook as it came, unprocessed" do
    event = WhatsappEvent.record!(PAYLOAD, dedup_key: "wamid.A")

    assert_equal(PAYLOAD, event.reload.payload)
    assert_not(event.processed?)
    assert_includes(WhatsappEvent.unprocessed, event)
  end

  test "a webhook Meta sends again is saved once" do
    first = WhatsappEvent.record!(PAYLOAD, dedup_key: "wamid.A")

    again = WhatsappEvent.record!(PAYLOAD.merge("retried" => true), dedup_key: "wamid.A")

    assert_equal(first, again)
    assert_equal(1, WhatsappEvent.where(dedup_key: "wamid.A").count)
    assert_equal(PAYLOAD, again.payload, "the first copy stays")
  end

  # Inside a transaction, a unique violation would abort everything after
  # it: the duplicate must not raise.
  test "a duplicate inside a transaction leaves the transaction usable" do
    WhatsappEvent.record!(PAYLOAD, dedup_key: "wamid.A")

    WhatsappEvent.transaction do
      WhatsappEvent.record!(PAYLOAD, dedup_key: "wamid.A")
      assert_equal(1, WhatsappEvent.count)
    end
  end

  test "webhooks without a key are each kept" do
    2.times { WhatsappEvent.record!(PAYLOAD) }

    assert_equal(2, WhatsappEvent.count)
  end
end
