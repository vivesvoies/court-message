# == Schema Information
#
# Table name: messages
#
#  id                   :bigint           not null, primary key
#  channel              :string           default("sms"), not null
#  channel_pinned       :boolean          default(FALSE), not null
#  claimed_at           :datetime
#  content              :string
#  event_at             :datetime
#  fields               :jsonb
#  held_at              :datetime
#  media_status         :string
#  outbound_uuid        :uuid
#  provider_info        :jsonb
#  read_at              :datetime
#  sender_type          :string           not null
#  status               :enum             default("unsent"), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  conversation_id      :bigint           not null
#  in_reply_to_id       :bigint
#  phone_line_id        :bigint
#  provider_message_id  :string
#  sender_id            :bigint           not null
#  team_template_id     :bigint
#  whatsapp_template_id :bigint
#
# Indexes
#
#  index_messages_on_conversation_id              (conversation_id)
#  index_messages_on_held_at                      (held_at) WHERE (held_at IS NOT NULL)
#  index_messages_on_in_reply_to_id               (in_reply_to_id) WHERE (in_reply_to_id IS NOT NULL)
#  index_messages_on_media_status_and_created_at  (media_status,created_at) WHERE (media_status IS NOT NULL)
#  index_messages_on_modem_message_id             (((provider_info ->> 'modem_message_id'::text))) WHERE ((provider_info ->> 'modem_message_id'::text) IS NOT NULL)
#  index_messages_on_outbound_uuid                (outbound_uuid)
#  index_messages_on_phone_line_id                (phone_line_id)
#  index_messages_on_provider_message_id          (provider_message_id) UNIQUE WHERE (provider_message_id IS NOT NULL)
#  index_messages_on_sender                       (sender_type,sender_id)
#  index_messages_on_team_template_id             (team_template_id) WHERE (team_template_id IS NOT NULL)
#  index_messages_on_unsent_sms_claimable         (phone_line_id,created_at) WHERE ((status = 'unsent'::message_status) AND ((channel)::text = 'sms'::text))
#  index_messages_on_whatsapp_template_id         (whatsapp_template_id) WHERE (whatsapp_template_id IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (conversation_id => conversations.id)
#  fk_rails_...  (in_reply_to_id => messages.id) ON DELETE => nullify
#  fk_rails_...  (phone_line_id => phone_lines.id)
#  fk_rails_...  (team_template_id => team_templates.id)
#  fk_rails_...  (whatsapp_template_id => whatsapp_templates.id)
#
require "test_helper"

class MessageTest
  class MessageStatus < ActiveSupport::TestCase
    def test_default_status
      m = Message.new
      assert(m.unsent_status?)
    end

    def test_direction
      message_from_user = create(:outbound_message)
      message_from_contact = create(:inbound_message)

      assert_equal(message_from_user.direction, :outbound)
      assert_equal(message_from_contact.direction, :inbound)
    end

    def test_a_message_is_an_sms_unless_said_otherwise
      message = Message.new

      assert(message.sms_channel?)
      assert_not(message.channel_pinned?)
    end

    def test_refuses_a_channel_it_does_not_know
      message = build(:outbound_message, channel: "carrier_pigeon")

      assert_not(message.valid?)
      assert(message.errors.added?(:channel, :inclusion, value: "carrier_pigeon"))
    end

    # WhatsApp may post the same message twice: one row per WhatsApp id.
    def test_one_message_per_provider_id
      create(:inbound_message, channel: :whatsapp, provider_message_id: "wamid.HBgLMzM2Mzk5ODAwMDEVAgASGBQzQUY")
      2.times { create(:inbound_message) }

      assert_raises(ActiveRecord::RecordNotUnique) do
        create(:inbound_message, channel: :whatsapp, provider_message_id: "wamid.HBgLMzM2Mzk5ODAwMDEVAgASGBQzQUY")
      end
    end

    def test_keeps_a_modeles_fields_and_its_template
      template = create(:whatsapp_template)
      message = create(:outbound_message, channel: :whatsapp, whatsapp_template: template,
        fields: { "date" => "2026-12-01", "heure" => "14:30" }, event_at: Time.zone.parse("2026-12-01 14:30"))

      message.reload
      assert_equal({ "date" => "2026-12-01", "heure" => "14:30" }, message.fields)
      assert_equal(template, message.whatsapp_template)
      assert_not(template.destroy, "a template messages went with stays")
    end

    def test_valid_statuses
      valid_statuses = %w[inbound unsent submitted delivered rejected undeliverable expired failed deleted]
      message = Message.new(content: "Test content", conversation: create(:conversation), sender: create(:contact))

      valid_statuses.each do |status|
        message.status = status
        assert message.valid?
      end
    end

    def test_invalid_status
      message = Message.new(content: "Test content", conversation: create(:conversation), sender: create(:contact))
      assert_raises ArgumentError do
        message.status = "invalid_status"
      end
    end
  end

  class MessageValidations < ActiveSupport::TestCase
    def test_content
      m = create(:outbound_message)
      assert(m.valid?)

      m.content = "       " # tabs, spaces, nbsps
      assert_not(m.valid?)
    end

    def test_content_size
      content = "This is a long message " * 50
      m = create(:outbound_message, content: content)

      assert(m.valid?)
      assert(m.content == content)
    end

    def test_nullify_last_message
      message = create(:outbound_message)
      conversation = message.conversation

      conversation.update(last_message_id: message.id)
      message.destroy

      assert_nil conversation.reload.last_message_id
    end

    def test_destroying_last_message_reassigns_to_previous_message
      conversation = create(:conversation)
      older = create(:outbound_message, conversation:, created_at: 2.hours.ago)
      newer = create(:outbound_message, conversation:, created_at: 1.hour.ago)

      assert_equal(newer, conversation.reload.last_message)
      newer.destroy

      assert_equal(older, conversation.reload.last_message)
    end

    def test_destroying_another_message_keeps_last_message
      conversation = create(:conversation)
      older = create(:outbound_message, conversation:, created_at: 2.hours.ago)
      newer = create(:outbound_message, conversation:, created_at: 1.hour.ago)

      older.destroy

      assert_equal(newer, conversation.reload.last_message)
    end

    def test_creating_a_message_sets_conversation_last_message
      conversation = create(:conversation)
      message = create(:outbound_message, conversation:)

      assert_equal(message, conversation.reload.last_message)
    end
  end

  class ProviderStatus < ActiveSupport::TestCase
    setup do
      @message = create(:outbound_message, outbound_uuid: SecureRandom.uuid, status: :unsent)
    end

    def test_applies_every_status_a_provider_may_report
      Message::PROVIDER_STATUSES.each do |status|
        @message.update_columns(status: "unsent")

        assert(@message.record_provider_status!(status))
        assert_equal(status, @message.reload.status)
      end
    end

    def test_refuses_the_statuses_that_are_ours_alone
      %w[inbound unsent deleted bogus].each do |status|
        assert_not(@message.record_provider_status!(status), status)
      end
      assert_equal("unsent", @message.reload.status)
    end

    def test_a_late_submitted_never_undoes_what_the_network_said
      Message::FINAL_STATUSES.each do |final|
        @message.update_columns(status: final)

        assert(@message.record_provider_status!("submitted"), "ignored, not refused: the caller must not retry")
        assert_equal(final, @message.reload.status)
      end
    end

    def test_nothing_replaces_delivered
      (Message::PROVIDER_STATUSES - [ "delivered" ]).each do |late|
        @message.update_columns(status: "delivered", provider_info: { "delivery_report" => { "code" => 0 } })

        assert(@message.record_provider_status!(late, report: { "code" => 0x65 }), "ignored, not refused: #{late}")
        assert_equal("delivered", @message.reload.status, late)
        assert_equal({ "code" => 0 }, @message.provider_info["delivery_report"], "the ignored report leaves the kept one alone")
      end
    end

    def test_delivered_follows_an_earlier_failure
      %w[failed rejected undeliverable expired].each do |earlier|
        @message.update_columns(status: earlier)

        @message.record_provider_status!("delivered")

        assert_equal("delivered", @message.reload.status, earlier)
      end
    end

    def test_submitted_still_follows_a_modem_failure_retried_by_the_gateway
      @message.update_columns(status: "failed")

      @message.record_provider_status!("submitted")

      assert_equal("submitted", @message.reload.status)
    end

    def test_keeps_the_report_next_to_what_the_message_already_knew
      @message.update_columns(provider_info: { "fallback" => { "from" => "+33600000000" } })

      @message.record_provider_status!(:undeliverable, report: { "code" => 0x65 })

      assert_equal(
        { "fallback" => { "from" => "+33600000000" }, "delivery_report" => { "code" => 0x65 } },
        @message.reload.provider_info
      )
    end

    def test_reads_the_status_as_it_is_in_the_database_not_a_stale_copy
      stale = Message.find(@message.id)
      Message.find(@message.id).record_provider_status!("delivered")

      stale.record_provider_status!("submitted")

      assert_equal("delivered", @message.reload.status, "the row lock reloads before deciding")
    end
  end
end
