require "test_helper"
require_relative "../support/whatsapp_sends"

# Free words for a person whose WhatsApp window is closed: held behind a
# knock, released at once and exactly once when the person taps or writes,
# handed to SMS once when the knock fails (WhatsappKnock).
class WhatsappKnockTest < ActiveSupport::TestCase
  include WhatsappSends
  include ActiveJob::TestHelper

  setup do
    travel_to Time.zone.local(2026, 12, 1, 9, 0)
    @conversation = knock_conversation(line: whatsapp_line(provider: "sms_gateway", sms_gateway: create(:sms_gateway)))
  end

  teardown { travel_back }

  def knock!(message, *answers)
    @client = FakeClient.new(*answers)
    result = WhatsappProvider.new(client: @client).submit(message)
    message.reload
    result
  end

  def knock_wamid(message) = MessageAttempt.find(message.knock_attempt_id).provider_message_id

  # The person's message arrives (a tap on the knock, or anything else),
  # and the jobs it queued run, sending through `client`.
  def person_writes(fixture = :message_button, client: (@release_client ||= FakeClient.new), **vars)
    WhatsappClient.stub(:new, client) do
      perform_enqueued_jobs(only: WhatsappReleaseJob) do
        receive_whatsapp(fixture, from: "33639980041", bsuid: @recipient.bsuid, **vars)
      end
    end
  end

  def tap(message, **vars)
    person_writes(:message_button, context_id: knock_wamid(message), button_text: "Lire la r\\u00e9ponse",
      button_payload: "", **vars)
  end

  def text_sends(client = @release_client) = client.calls.map { |call| call[:payload] }.select { |payload| payload[:type] == "text" }

  def status_label(message)
    ApplicationController.helpers.message_status_label(message.reload)
  end

  test "the knock is the one Meta approved as utility, `reponse_en_attente` first, never a marketing one" do
    other = create(:whatsapp_template, name: "message_en_attente", template_key: nil, category: "marketing")
    assert_equal @knock_template, WhatsappKnock.template_for(@line)

    @knock_template.update!(status: "pending")
    assert_nil WhatsappKnock.template_for(@line), "message_en_attente is marketing"

    other.update!(category: "utility")
    assert_equal other, WhatsappKnock.template_for(@line)
    assert_equal "Lire le message", WhatsappKnock::TEMPLATES[other.name]

    @knock_template.update!(status: "approved")
    ENV["WHATSAPP_KNOCK_TEMPLATES"] = "message_en_attente, reponse_en_attente"
    assert_equal other, WhatsappKnock.template_for(@line)
  ensure
    ENV.delete("WHATSAPP_KNOCK_TEMPLATES")
  end

  test "free words go by SMS when no knock may go, and as a free reply while the window is open" do
    @knock_template.update!(category: "marketing")
    message = held_message(@conversation)
    assert @route.sms?
    assert_not message.held?

    @knock_template.update!(category: "utility")
    @recipient.update!(last_inbound_at: 1.hour.ago)
    message = held_message(@conversation)
    assert_equal "text", @route.kind
    assert_not message.held?
  end

  test "the agent's words wait; a knock goes as the template, with the subject; the bubble says what the person must do" do
    message = held_message(@conversation)

    assert @route.knock?
    assert_equal @knock_template, @route.whatsapp_template
    assert message.held?
    assert_equal :accepted, knock!(message).outcome

    payload = @client.calls.sole[:payload]
    assert_equal "template", payload[:type]
    assert_equal({ name: "reponse_en_attente", language: { code: "fr" },
                   components: [ { type: "body", parameters: [ { type: "text", parameter_name: "sujet", text: "vos démarches" } ] } ] },
      payload[:template])
    attempt = message.attempts.sole
    assert_equal "knock", attempt.kind
    assert_equal WhatsappSpend::PAID_SEND_CENTS, attempt.price_cents
    assert message.held?, "the words wait for the tap"
    assert message.unsent_status?
    assert_nil message.provider_message_id, "the knock's id is not the message's"
    assert_equal "En attente : la personne doit appuyer sur « Lire la réponse »", status_label(message)
  end

  test "the tap releases the words at once, as free text, and shows as the person's message" do
    message = held_message(@conversation)
    knock!(message)

    tap(message)

    assert_equal [ message.content ], text_sends.map { |payload| payload[:text][:body] }
    message.reload
    assert_not message.held?
    assert message.submitted_status?
    assert_equal "text", message.attempts.order(:id).last.kind
    tapped = Message.inbound_status.sole
    assert_equal "Lire la réponse", tapped.content
    assert_equal message, tapped.in_reply_to
    assert @conversation.reload.unread?
  end

  test "held words never go as text before the person writes, whatever asks" do
    message = held_message(@conversation)
    knock!(message)
    @recipient.update!(last_inbound_at: 1.minute.ago)

    client = FakeClient.new
    assert_equal :pending, WhatsappProvider.new(client:).submit(message.reload, kind: "text").outcome
    assert_nil WhatsappKnock.send_released!(message, provider: WhatsappProvider.new(client:))
    assert_empty client.calls
    assert message.reload.held?
  end

  test "words released whose free send Meta refused for a while go again as text on « Réessayer », never as the knock" do
    message = held_message(@conversation)
    knock!(message)
    person_writes(:message_text, client: FakeClient.new(meta_refuses(131056)))
    assert message.reload.failed_status?

    client = FakeClient.new
    message.prepare_retry
    message.update!(status: :unsent, phone_line: @line)
    WhatsappClient.stub(:new, client) { OutboundMessagesService.new(message).submit! }

    assert_equal "text", client.calls.sole[:payload][:type]
  end

  test "the same tap delivered twice, or tapped twice, sends the words once" do
    message = held_message(@conversation)
    knock!(message)
    wamid = "wamid.#{SecureRandom.hex(8)}"

    tap(message, wamid:)
    tap(message, wamid:)
    tap(message)

    assert_equal 1, text_sends.size
    assert_equal 2, Message.inbound_status.count, "two taps, two bubbles; the repeated webhook, none"
  end

  test "the release job run twice, or the sweep after it, sends the words once" do
    message = held_message(@conversation)
    knock!(message)
    person_writes(:message_text)

    client = FakeClient.new
    WhatsappClient.stub(:new, client) do
      WhatsappReleaseJob.perform_now([ message.id ])
      travel 15.minutes
      WhatsappKnock.sweep!
    end

    assert_empty client.calls
    assert_equal 1, text_sends.size
  end

  test "any message from the person releases the words, a tap that follows sends nothing more" do
    message = held_message(@conversation)
    knock!(message)

    person_writes(:message_text, body: "Bonjour")
    tap(message)

    assert_equal 1, text_sends.size
    assert message.reload.submitted_status?
  end

  test "a late message from before the window, retried by Meta, releases nothing" do
    message = held_message(@conversation)
    knock!(message)

    person_writes(:message_text, timestamp: 2.days.ago.to_i)

    assert_empty text_sends
    assert message.reload.held?
  end

  test "Meta refuses the knock (no WhatsApp on the number): SMS takes over the words once, the person marked unreachable" do
    message = held_message(@conversation)

    result = knock!(message, meta_refuses(131026))

    assert_equal :refused, result.outcome
    assert_equal :sms, result.fallback
    assert message.sms_channel?
    assert_not message.held?
    assert message.outbound_uuid
    assert @recipient.reload.unreachable?
    assert_equal [ message ], @line.sms_gateway.claim_messages!.to_a
    assert_equal 0, WhatsappSpend.sole.cents, "a refused knock costs nothing"
  end

  test "once SMS took the words over, the person's message releases nothing" do
    message = held_message(@conversation)
    knock!(message, meta_refuses(131026))

    person_writes(:message_text)

    assert_empty text_sends
    assert message.reload.sms_channel?
  end

  test "a knock refused for any other reason goes by SMS too: held words can't wait for a « Réessayer »" do
    message = held_message(@conversation)

    knock!(message, meta_refuses(131056))

    assert message.sms_channel?
    assert_equal "131056", message.provider_info.dig("whatsapp_fallback", "code")
  end

  test "the knock fails by webhook: one SMS, however many times Meta says so" do
    message = held_message(@conversation)
    knock!(message)
    wamid = knock_wamid(message)

    2.times { receive_whatsapp(:status_failed, wamid:, code: 131026) }

    message.reload
    assert message.sms_channel?
    assert_equal [ message ], @line.sms_gateway.claim_messages!.to_a
    assert_empty @line.sms_gateway.claim_messages!.to_a
  end

  test "a knock failing after the tap released the words changes nothing" do
    message = held_message(@conversation)
    knock!(message)
    tap(message)

    receive_whatsapp(:status_failed, wamid: knock_wamid(message), code: 131026)

    message.reload
    assert message.whatsapp_channel?
    assert message.submitted_status?
    assert_empty @line.sms_gateway.claim_messages!.to_a
  end

  test "the knock's statuses never move the message: delivered, read" do
    message = held_message(@conversation)
    knock!(message)

    %w[sent delivered read].each { |status| receive_whatsapp(:status, wamid: knock_wamid(message), status:) }

    message.reload
    assert message.unsent_status?
    assert message.held?
    assert_nil message.read_at
    assert_equal "read", message.attempts.sole.status
  end

  test "a person our SMS don't reach: « Message non distribué », the conversation unread" do
    @contact.update!(sms_refused_at: Time.current)
    message = held_message(@conversation)
    @conversation.mark_as_read!

    knock!(message, meta_refuses(131026))

    assert message.undeliverable_status?
    assert_not message.held?
    assert @conversation.reload.unread?
    assert_empty @line.sms_gateway.claim_messages!.to_a
  end

  test "a knock Meta stopped between the composer and the send: SMS, nothing sent to Meta" do
    message = held_message(@conversation)
    @knock_template.update!(status: "paused")

    result = knock!(message)

    assert_equal :walled, result.outcome
    assert_equal :template_unusable, result.reason
    assert_empty @client.calls
    assert message.sms_channel?
  end

  test "the walls of paid sends hold for the knock: the kill switch, the cap per person, a person now on SMS" do
    message = held_message(@conversation)
    ENV["WHATSAPP_PAID_SENDS"] = "off"
    assert_not ChannelRouting.new(Message.new(conversation: @conversation)).knock_available?, "not offered"
    assert_equal :paid_sends_off, knock!(message).reason, "nor sent, when it was switched off after the composer"
    assert message.sms_channel?
    ENV.delete("WHATSAPP_PAID_SENDS")

    3.times { create(:message_attempt, message: create(:outbound_message, conversation: @conversation), kind: "template", status: "accepted") }
    assert_equal :person_cap, knock!(held_message(@conversation)).reason
    MessageAttempt.delete_all

    message = held_message(@conversation)
    Contact.where(id: @contact.id).update_all(preferred_channel: "sms")
    assert_equal :sms_preferred, knock!(message).reason
    assert message.sms_channel?
    assert_empty @client.calls
  ensure
    ENV.delete("WHATSAPP_PAID_SENDS")
  end

  test "one waiting knock per person: a second message waits with the first, and both go, in order, on the tap" do
    first = held_message(@conversation, content: "Premier message")
    knock!(first)
    other_team = create(:team, phone_line: @line, default_channel: "whatsapp")
    other = create(:contact, team: other_team, phone: @contact.phone, whatsapp_recipient: @recipient).find_or_create_conversation!
    second = held_message(other, content: "Second message")

    result = knock!(second)

    assert_equal :held, result.outcome
    assert_empty @client.calls, "no second knock"
    assert_equal first.knock_attempt_id, second.knock_attempt_id
    assert_empty second.attempts

    tap(first)
    assert_equal [ "Premier message", "Second message" ], text_sends.map { |payload| payload[:text][:body] }
  end

  test "the person writes while the knock is still leaving: the words go once, the knock's late answer changes nothing" do
    message = held_message(@conversation)
    @client = FakeClient.new { person_writes(:message_text) }
    WhatsappProvider.new(client: @client).submit(message)

    message.reload
    assert_equal 1, text_sends.size
    assert message.submitted_status?
    assert_equal %w[abandoned accepted], message.attempts.order(:id).map(&:status)
  end

  test "a second message held while the first's knock is leaving joins it, and goes by SMS with it when Meta refuses" do
    first = held_message(@conversation, content: "Premier message")
    second = held_message(@conversation, content: "Second message")
    joined = nil
    @client = FakeClient.new(meta_refuses(131026)) { joined = WhatsappProvider.new(client: FakeClient.new).submit(second) }
    WhatsappProvider.new(client: @client).submit(first)

    assert_equal :held, joined.outcome
    assert first.reload.sms_channel?
    assert second.reload.sms_channel?
    assert_equal 2, @line.sms_gateway.claim_messages!.size
  end

  test "a knock failing hands every message held behind it to SMS" do
    first = held_message(@conversation, content: "Premier message")
    knock!(first)
    second = held_message(@conversation, content: "Second message")
    knock!(second)

    receive_whatsapp(:status_failed, wamid: knock_wamid(first), code: 131026)

    assert first.reload.sms_channel?
    assert second.reload.sms_channel?
    assert_equal 2, @line.sms_gateway.claim_messages!.size
  end

  test "once the waiting knock failed, a new message knocks again" do
    first = held_message(@conversation)
    knock!(first, meta_refuses(131056))

    second = held_message(@conversation)
    assert_equal :accepted, knock!(second).outcome
    assert_equal 1, @client.calls.size
  end

  test "a knock whose answer was lost: the person's message still releases the words, and settles it" do
    message = held_message(@conversation)
    knock!(message, :undetermined)
    attempt = message.attempts.sole
    assert attempt.pending?

    person_writes(:message_text)

    assert_equal "abandoned", attempt.reload.status
    assert_equal 1, text_sends.size
  end

  test "a knock billed as marketing stops its template" do
    message = held_message(@conversation)
    knock!(message)

    receive_whatsapp(:status, wamid: knock_wamid(message), status: "delivered", billable: true, category: "marketing")

    assert_equal "marketing", @knock_template.reload.category
    assert_not ChannelRouting.new(Message.new(conversation: @conversation)).knock_available?
  end

  test "not tapped after a day: « Pas encore lu », and nothing is sent by itself" do
    message = held_message(@conversation)
    knock!(message)

    travel 23.hours
    assert_not message.knock_untapped?
    travel 2.hours
    assert message.knock_untapped?
    assert_equal "Pas encore lu : la personne n’a pas appuyé sur le bouton", status_label(message)

    WhatsappKnock.sweep!
    assert_equal 1, @client.calls.size
    assert message.reload.held?
    assert_empty @line.sms_gateway.claim_messages!.to_a
  end

  test "the sweep sends what the release job never did" do
    message = held_message(@conversation)
    knock!(message)
    receive_whatsapp(:message_text, from: "33639980041", bsuid: @recipient.bsuid)
    clear_enqueued_jobs

    client = FakeClient.new
    WhatsappClient.stub(:new, client) do
      travel 1.minute
      assert_empty WhatsappKnock.sweep!, "the job has two minutes"
      travel 2.minutes
      assert_equal({ sent: 1 }, WhatsappKnock.sweep!)
    end

    assert_equal "text", client.calls.sole[:payload][:type]
  end

  test "a take-over decided while the words were held matches nothing once the tap released them" do
    message = held_message(@conversation)
    knock!(message)
    attempt = MessageAttempt.find(message.knock_attempt_id)
    WhatsappKnock.release!(@recipient)

    assert_nil WhatsappFallback.take_over!(message, attempt:, reason: :agent)
    assert message.reload.whatsapp_channel?
  end

  test "a message SMS took over between the release's read and its update is left alone" do
    message = held_message(@conversation)
    knock!(message)
    WhatsappFallback.take_over!(message, attempt: MessageAttempt.find(message.knock_attempt_id), reason: :agent)

    WhatsappKnock.stub(:held_for, Message.where(id: message.id)) do
      assert_empty WhatsappKnock.release!(@recipient)
    end
    assert_nil message.reload.knock_info["released_at"]
  end

  test "a knock that failed with words still held behind it: the sweep hands them to SMS, and a new message knocks again" do
    message = held_message(@conversation)
    knock!(message)
    MessageAttempt.where(id: message.knock_attempt_id).update_all(status: "failed")

    second = held_message(@conversation)
    assert_equal :accepted, knock!(second).outcome, "a failed knock waits for nothing"

    assert_equal({ sms: 1 }, WhatsappKnock.sweep!)
    assert message.reload.sms_channel?
    assert second.reload.held?
  end

  test "a knock nobody tapped for a day no longer waits: a new message knocks again, with its own subject" do
    first = held_message(@conversation)
    knock!(first)
    travel 25.hours

    second = held_message(@conversation, subject: "votre rendez-vous")
    assert_equal :accepted, knock!(second).outcome
    assert_equal "votre rendez-vous", @client.calls.sole[:payload][:template][:components].first[:parameters].first[:text]
    assert_not second.knock_untapped?
  end

  test "the sweep never hands to SMS a message without a knock that a tap released after the sweep read it" do
    message = held_message(@conversation)
    travel 11.minutes
    stale = Message.where(id: message.id).to_a
    WhatsappKnock.release!(@recipient)

    WhatsappKnock.stub(:lost_knocks, Message.where(id: stale.map(&:id))) do
      assert_empty WhatsappKnock.sweep!
    end
    assert message.reload.whatsapp_channel?
  end

  test "the health check says when no knock is usable on a line's account" do
    @knock_template.update!(category: "marketing")

    issue = SmsGatewayHealthService.new.issues.find { |candidate| candidate.message.start_with?("no WhatsApp knock usable") }
    assert issue
    assert_includes issue.message, "reponse_en_attente: approved, marketing"

    @knock_template.update!(category: "utility")
    assert_not(SmsGatewayHealthService.new.issues.any? { |candidate| candidate.message.start_with?("no WhatsApp knock usable") })
  end

  test "a held message whose knock never left goes by SMS after 10 minutes" do
    message = held_message(@conversation)

    travel 11.minutes
    assert_equal({ sms: 1 }, WhatsappKnock.sweep!)

    assert message.reload.sms_channel?
    assert_equal "knock_not_sent", message.provider_info.dig("whatsapp_fallback", "reason")
  end

  test "the health check counts messages held for over a day, and those the sweep left" do
    message = held_message(@conversation)
    knock!(message)
    lost = held_message(@conversation)

    travel 25.hours
    issues = SmsGatewayHealthService.new.issues.map(&:message)

    assert(issues.any? { |issue| issue.start_with?("1 message(s) held for over 24 hours") })
    assert(issues.any? { |issue| issue.start_with?("1 held WhatsApp message(s) neither knocked for nor sent") })
    assert lost.reload.held?
  end
end
