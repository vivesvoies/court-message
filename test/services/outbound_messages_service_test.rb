require "test_helper"

class OutboundMessagesServiceTest < ActiveSupport::TestCase
  def setup
    Current.user = create(:user)

    c = create(:conversation)
    @message = Message.new({ content: "Lorem Ipsum", conversation_id: c.id, sender: Current.user })
    @contact = c.contact
    # With no PhoneLine configured, sends fall back to the legacy number.
    @from = PhoneLine.legacy_number
    @provider = Minitest::Mock.new
    @outbound_message = OutboundMessagesService.new(@message, @provider)
  end

  def test_creates_message_instance
    assert(@outbound_message.message.unsent_status?)
    assert(@outbound_message.message.valid?)
  end

  def test_submits_message_to_service
    @provider.expect(:submit,
      Provider::Result.new(success: true, message_uuid: SecureRandom.uuid),
      from: @from, to: @contact.phone, content: "Lorem Ipsum", reference: String
    )

    assert(@outbound_message.submit!)
    assert(@outbound_message.message.submitted_status?)
    assert(@outbound_message.message.outbound_uuid.present?)
    assert(@outbound_message.message.valid?)

    @provider.verify
  end

  def test_submits_message_to_service_unavailable
    @provider.expect(:submit,
      Provider::Result.new(success: false, error: "HTTP Status: 503, Response Body: Service Unavailable."),
      from: @from, to: @contact.phone, content: "Lorem Ipsum", reference: String
    )

    assert_not(@outbound_message.submit!)
    assert(@outbound_message.message.failed_status?)
    assert(@outbound_message.message.save!)

    @provider.verify
  end

  def test_submits_message_to_service_failure_without_error_details
    @provider.expect(:submit,
      Provider::Result.new(success: false),
      from: @from, to: @contact.phone, content: "Lorem Ipsum", reference: String
    )

    assert_not(@outbound_message.submit!)
    assert(@outbound_message.message.failed_status?)
    assert(@outbound_message.message.save!)

    @provider.verify
  end

  def test_queued_result_keeps_message_unsent
    @provider.expect(:submit,
      Provider::Result.new(success: true, queued: true, message_uuid: SecureRandom.uuid),
      from: @from, to: @contact.phone, content: "Lorem Ipsum", reference: String
    )

    assert(@outbound_message.submit!)
    assert(@outbound_message.message.unsent_status?)
    assert(@outbound_message.message.outbound_uuid.present?)

    @provider.verify
  end

  def test_routes_through_the_team_phone_line
    line = create(:phone_line)
    conversation = create(:conversation)
    conversation.contact.team.update!(phone_line: line)

    service = OutboundMessagesService.new(Message.new(content: "Hi", conversation:, sender: Current.user), @provider)

    assert_equal(line, service.message.phone_line)
  end

  def test_routes_through_the_fallback_line_when_the_team_line_is_inactive
    fallback = create(:phone_line)
    line = create(:phone_line, active: false, fallback_phone_line: fallback)
    conversation = create(:conversation)
    conversation.contact.team.update!(phone_line: line)

    service = OutboundMessagesService.new(Message.new(content: "Hi", conversation:, sender: Current.user), @provider)

    assert_equal(fallback, service.message.phone_line)
  end

  def test_sends_through_vonage_fallback_while_the_team_gateway_is_offline
    fallback = create(:phone_line)
    line = create(:gateway_phone_line, :online, fallback_phone_line: fallback)
    line.sms_gateway.update!(last_seen_at: 1.hour.ago)
    conversation = create(:conversation)
    conversation.contact.team.update!(phone_line: line)
    message = Message.new(content: "Hi", conversation:, sender: Current.user)

    service = OutboundMessagesService.new(message)

    assert(service.submit!)
    assert_equal(fallback, message.phone_line)
    assert(message.submitted_status?, "sent right away, not queued on the offline gateway")
  end

  def test_routes_through_the_default_line_without_a_team_line
    default = create(:phone_line, default: true)

    service = OutboundMessagesService.new(Message.new(content: "Hi", conversation: create(:conversation), sender: Current.user), @provider)

    assert_equal(default, service.message.phone_line)
  end

  def test_selects_sms_gateway_provider_for_gateway_lines
    line = create(:gateway_phone_line)
    message = Message.new(content: "Lorem Ipsum", conversation: @message.conversation, sender: Current.user, phone_line: line)

    service = OutboundMessagesService.new(message)

    assert(service.submit!)
    # Queued for the gateway: stays unsent until the gateway claims it and
    # reports the outcome, but already has an outbound UUID.
    assert(message.unsent_status?)
    assert(message.outbound_uuid.present?)
    assert(message.persisted?)
  end

  # A provider whose #submit runs a block, to look at the message as the
  # database holds it while the SMS is being handed over.
  class ProbeProvider < Provider
    def initialize(result: nil, &during)
      @result = result || Provider::Result.new(success: true, message_uuid: SecureRandom.uuid)
      @during = during
    end

    attr_reader :reference

    def submit(from:, to:, content:, reference: nil)
      @reference = reference
      @during&.call
      @result
    end
  end

  def test_saves_the_attempt_before_calling_the_provider
    seen = nil
    provider = ProbeProvider.new { seen = Message.find(@message.id) }

    OutboundMessagesService.new(@message, provider).submit!

    assert(seen, "the message is in the database before the provider is called")
    assert_nil(seen.outbound_uuid)
    assert_equal(provider.reference, seen.provider_info.dig("submission", "reference"), "the reference sent is the one saved")
    assert(seen.provider_info.dig("submission", "at"))
  end

  def test_never_hands_an_invalid_message_to_a_provider
    @message.content = ""
    provider = ProbeProvider.new { flunk("an invalid message reached the provider") }

    assert_not(OutboundMessagesService.new(@message, provider).submit!)
  end

  def test_a_send_cut_short_leaves_an_unanswered_submission
    provider = ProbeProvider.new { raise "the app died here" }

    assert_raises(RuntimeError) { OutboundMessagesService.new(@message, provider).submit! }

    message = Message.find(@message.id)
    assert(message.unsent_status?)
    assert_includes(Message.unanswered_submissions(before: 1.minute.from_now), message)
    assert_not_includes(Message.unanswered_submissions(before: 1.minute.ago), message, "a send in progress is given time")
  end

  def test_a_lost_answer_is_neither_a_failure_to_retry_nor_a_send
    provider = ProbeProvider.new(result: Provider::Result.new(success: false, undetermined: true, error: "Net::ReadTimeout"))

    assert(OutboundMessagesService.new(@message, provider).submit!, "the agent is not told it failed: it may have gone out")

    message = Message.find(@message.id)
    assert(message.unsent_status?)
    assert_nil(message.outbound_uuid)
    assert_not(message.retryable?, "no Réessayer for a message that may have been sent")
    assert_includes(Message.unanswered_submissions(before: 1.minute.from_now), message)
  end

  def test_keeps_what_a_callback_recorded_while_the_provider_was_answering
    uuid = SecureRandom.uuid
    provider = ProbeProvider.new(result: Provider::Result.new(success: true, message_uuid: uuid)) do
      # Vonage's delivery callback beats the provider's answer: it adopts the
      # uuid by reference and records the delivery.
      Message.find(@message.id).tap { |m| m.update_columns(outbound_uuid: uuid) }.record_provider_status!("delivered")
    end

    assert(OutboundMessagesService.new(@message, provider).submit!)

    assert_equal("delivered", @message.reload.status, "the answer's 'submitted' must not overwrite it")
    assert_equal(uuid, @message.outbound_uuid)
  end

  def test_a_new_attempt_drops_the_previous_lines_uuid_until_its_provider_answers
    line = create(:gateway_phone_line)
    @message.phone_line = line
    @message.outbound_uuid = SecureRandom.uuid # the gateway's, before a fallback
    seen = nil

    OutboundMessagesService.new(@message, ProbeProvider.new { seen = Message.find(@message.id) }).submit!

    assert_nil(seen.outbound_uuid)
  end
end
