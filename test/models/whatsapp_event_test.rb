# == Schema Information
#
# Table name: whatsapp_events
#
#  id            :bigint           not null, primary key
#  dedup_key     :string
#  error         :text
#  handled_items :jsonb            not null
#  payload       :jsonb            not null
#  processed_at  :datetime
#  received_at   :datetime         not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#
# Indexes
#
#  index_whatsapp_events_on_dedup_key    (dedup_key) UNIQUE WHERE (dedup_key IS NOT NULL)
#  index_whatsapp_events_on_received_at  (received_at)
#  index_whatsapp_events_unprocessed     (received_at) WHERE (processed_at IS NULL)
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

  test "the sweep processes what the request left, and leaves a request at work alone" do
    line = create(:phone_line, whatsapp_phone_number_id: "106540352242922")
    create(:team).tap { |team| line.update!(inbound_team: team) }
    payload = ->(wamid) {
      { "object" => "whatsapp_business_account", "entry" => [ { "id" => "1", "changes" => [ { "field" => "messages", "value" => {
        "metadata" => { "phone_number_id" => "106540352242922" },
        "messages" => [ { "from" => "33639980070", "id" => wamid, "timestamp" => Time.current.to_i.to_s, "type" => "text", "text" => { "body" => "Bonjour" } } ]
      } } ] } ] }
    }
    left = WhatsappEvent.record!(payload.("wamid.left"), received_at: 5.minutes.ago)
    fresh = WhatsappEvent.record!(payload.("wamid.fresh"))
    done = WhatsappEvent.record!(payload.("wamid.done"), received_at: 5.minutes.ago)
    done.update!(processed_at: 4.minutes.ago)

    assert_equal({ processed: 1, left: 0 }, WhatsappEvent.process_pending!)

    assert left.reload.processed?
    assert_not fresh.reload.processed?
    assert Message.exists?(provider_message_id: "wamid.left")
    assert_not Message.exists?(provider_message_id: "wamid.done")
  end

  test "the sweep counts an event that fails again as left" do
    WhatsappEvent.record!({ "entry" => [ { "changes" => [ { "field" => "messages", "value" => {
      "metadata" => { "phone_number_id" => "unknown" }, "messages" => [ { "id" => "wamid.x" } ]
    } } ] } ] }, received_at: 5.minutes.ago)

    assert_equal({ processed: 0, left: 1 }, WhatsappEvent.process_pending!)
  end

  test "deletes processed events after 30 days, never one still unprocessed" do
    old = create(:whatsapp_event, received_at: 31.days.ago, processed_at: 31.days.ago)
    stuck = create(:whatsapp_event, received_at: 31.days.ago)
    recent = create(:whatsapp_event, received_at: 29.days.ago, processed_at: 29.days.ago)

    assert_equal 1, WhatsappEvent.purge!

    assert_not WhatsappEvent.exists?(old.id)
    assert WhatsappEvent.exists?(stuck.id)
    assert WhatsappEvent.exists?(recent.id)
  end
end
