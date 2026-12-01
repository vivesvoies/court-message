require "test_helper"
require_relative "../support/whatsapp_sends"

# A reminder written from a team's modèle: which way it goes (rule 3 of
# ChannelRouting), how WhatsappProvider sends it, and the walls on the way.
class WhatsappRemindersTest < ActiveSupport::TestCase
  include WhatsappSends
  include ActionMailer::TestHelper

  setup do
    travel_to Time.zone.local(2026, 12, 1, 8, 0)
    @conversation = reminder_conversation
  end

  teardown { travel_back }

  def submit(message, *answers)
    @client = FakeClient.new(*answers)
    result = WhatsappProvider.new(client: @client).submit(message)
    message.reload
    result
  end

  test "window closed, a person we start with on WhatsApp: the modèle's template, its fields as named parameters" do
    message = reminder_message(@conversation, at: Time.zone.local(2026, 12, 1, 14, 30))

    assert @route.whatsapp?
    assert_equal "template", @route.kind
    assert_equal @whatsapp_template, @route.whatsapp_template
    assert_equal 2.hours.to_i, @route.ttl

    result = submit(message)

    assert_equal :accepted, result.outcome
    payload = @client.calls.sole[:payload]
    assert_equal "template", payload[:type]
    assert_equal({ name: "rappel_rdv", language: { code: "fr" },
                   components: [ { type: "body", parameters: [
                     { type: "text", parameter_name: "date", text: "mardi 1er décembre" },
                     { type: "text", parameter_name: "heure", text: "14 h 30" },
                     { type: "text", parameter_name: "conseiller", text: "Camille" },
                     { type: "text", parameter_name: "lieu", text: REMINDER_PLACE }
                   ] } ] }, payload[:template])
    assert_not payload.to_s.include?("ttl"), "Meta sets the time-to-live on the template, not per message"
    attempt = message.attempts.sole
    assert_equal "template", attempt.kind
    assert_equal Time.current + 2.hours, attempt.expires_at
    assert_equal WhatsappSpend::PAID_SEND_CENTS, attempt.price_cents
  end

  test "the time-to-live runs to 45 minutes before the appointment, 2 hours at most" do
    assert_equal 2.hours.to_i, ChannelRouting.reminder_ttl(Time.current + 5.hours)
    assert_equal 45.minutes.to_i, ChannelRouting.reminder_ttl(Time.current + 90.minutes)
    assert_equal 10.minutes.to_i, ChannelRouting.reminder_ttl(Time.current + 55.minutes)

    route = reminder_message(@conversation, at: Time.current + 90.minutes) && @route
    assert_equal "template", route.kind
    assert_equal 45.minutes.to_i, route.ttl
  end

  test "under 10 minutes left for WhatsApp, the reminder goes by SMS at once" do
    message = reminder_message(@conversation, at: Time.current + 54.minutes)

    assert @route.sms?
    assert_nil message.whatsapp_template
  end

  test "a person our SMS don't reach gets WhatsApp with the time left, and nothing when even that is too short" do
    @contact.update!(sms_refused_at: Time.current)

    reminder_message(@conversation, at: Time.current + 50.minutes)
    assert_equal "template", @route.kind
    assert_equal 5.minutes.to_i, @route.ttl

    reminder_message(@conversation, at: Time.current + 45.minutes)
    assert @route.blocked?, "not even Meta's 30 seconds left: « Envoyer quand même » by SMS"
  end

  test "a template Meta paused, rejected or moved out of utility is not used: SMS, and the composer says why" do
    %w[paused rejected pending].each do |status|
      @whatsapp_template.update!(status:)
      reminder_message(@conversation)
      assert @route.sms?, status
      assert_equal :reminder_unavailable, @route.reason
    end

    @whatsapp_template.update!(status: "approved", category: "marketing")
    reminder_message(@conversation)
    assert_equal :reminder_unavailable, @route.reason
  end

  test "paid sends switched off, or the month's budget spent: SMS" do
    ENV["WHATSAPP_PAID_SENDS"] = "off"
    reminder_message(@conversation)
    assert_equal :reminder_unavailable, @route.reason
    ENV.delete("WHATSAPP_PAID_SENDS")

    WhatsappSpend.lock_for!(@line).update!(cents: WhatsappSpend.budget_cents)
    reminder_message(@conversation)
    assert_equal :reminder_unavailable, @route.reason
  ensure
    ENV.delete("WHATSAPP_PAID_SENDS")
  end

  test "a person whose channel is SMS, or whose number has no WhatsApp, gets the reminder by SMS" do
    @contact.update!(preferred_channel: "sms")
    reminder_message(@conversation)
    assert @route.sms?
    assert_equal :default, @route.reason

    @contact.update!(preferred_channel: nil)
    @recipient.update!(unreachable_at: 1.day.ago)
    reminder_message(@conversation)
    assert @route.sms?
  end

  test "inside the window, a free message with the same words and its reply buttons, never the call button" do
    @recipient.update!(last_inbound_at: 1.hour.ago)
    message = reminder_message(@conversation)

    assert_equal "interactive", @route.kind
    assert_nil message.whatsapp_template

    submit(message)

    payload = @client.calls.sole[:payload]
    assert_equal "interactive", payload[:type]
    assert_equal({ type: "button", body: { text: message.content },
                   action: { buttons: [ { type: "reply", reply: { id: "confirm", title: "Je confirme" } },
                                        { type: "reply", reply: { id: "decline", title: "Je ne pourrai pas" } } ] } }, payload[:interactive])
    assert payload[:interactive][:action][:buttons].all? { |button| button[:reply][:title].length <= 20 }
    attempt = message.attempts.sole
    assert_equal "interactive", attempt.kind
    assert_nil attempt.price_cents, "free inside the window"
    assert_nil attempt.expires_at
  end

  test "budget wall at send: nothing reserved, SMS takes over at once" do
    message = reminder_message(@conversation)
    WhatsappSpend.lock_for!(@line).update!(cents: WhatsappSpend.budget_cents)

    result = submit(message)

    assert_equal :walled, result.outcome
    assert_equal :budget, result.reason
    assert_empty @client.calls
    assert message.sms_channel?
    assert message.channel_pinned?
    assert_equal message.content, Message.find(message.id).content, "the same words by SMS"
  end

  test "at most 3 paid sends to a person in 24 hours: the fourth reminder goes by SMS" do
    3.times do
      message = reminder_message(@conversation)
      assert_equal :accepted, submit(message).outcome
    end
    fourth = reminder_message(@conversation)
    assert @route.whatsapp?, "routing does not count: the provider does, under the person's lock"

    result = submit(fourth)

    assert_equal :walled, result.outcome
    assert_equal :person_cap, result.reason
    assert fourth.sms_channel?
  end

  test "a template paused between the composer and the send: SMS" do
    message = reminder_message(@conversation)
    @whatsapp_template.update!(status: "paused")

    result = submit(message)

    assert_equal :template_unusable, result.reason
    assert_empty @client.calls
    assert message.sms_channel?
  end

  test "sent again too close to the appointment: SMS, the time left read when it leaves" do
    message = reminder_message(@conversation, at: Time.current + 90.minutes)
    travel 40.minutes

    result = submit(message)

    assert_equal :too_late, result.reason
    assert_empty @client.calls
    assert message.sms_channel?
  end

  test "any refusal of a reminder's template hands it to SMS at once, where free text would wait for « Réessayer »" do
    message = reminder_message(@conversation)

    result = submit(message, meta_refuses(130_429))

    assert_equal :refused, result.outcome
    assert_equal :sms, result.fallback
    assert message.sms_channel?
    assert_equal 0, WhatsappSpend.lock_for!(@line).cents.to_i, "given back"
  end

  test "131026: SMS at once, and the number is remembered as having no WhatsApp" do
    message = reminder_message(@conversation)

    submit(message, meta_refuses(131_026))

    assert message.sms_channel?
    assert @recipient.reload.unreachable?
    reminder_message(@conversation)
    assert @route.sms?, "the next reminder goes by SMS"
  end

  test "a template Meta says is paused (132015): SMS, the template stops being used, and super admins are told once" do
    create(:user, role: :super_admin)
    message = reminder_message(@conversation)

    assert_emails 1 do
      submit(message, meta_refuses(132_015))
    end

    assert message.sms_channel?
    assert_equal "paused", @whatsapp_template.reload.status
    reminder_message(@conversation)
    assert_equal :reminder_unavailable, @route.reason
  end

  test "a person our SMS don't reach: a refused reminder ends « Message non distribué », the conversation unread" do
    @contact.update!(sms_refused_at: Time.current)
    message = reminder_message(@conversation)
    @conversation.mark_as_read!

    submit(message, meta_refuses(131_026))

    assert message.undeliverable_status?
    assert message.whatsapp_channel?
    assert @conversation.reload.unread?
  end

  test "a person who never wrote to us: the template goes, and their number gets its row on the line" do
    @contact.update_columns(whatsapp_recipient_id: nil)
    @recipient.destroy!
    message = reminder_message(@conversation)
    assert_equal "template", @route.kind

    result = submit(message, meta_refuses(131_026))

    assert_equal "33639980041", @client.calls.sole[:payload][:to]
    recipient = WhatsappRecipient.find_by!(phone_line: @line, phone: "+33639980041")
    assert_equal recipient.id, @contact.reload.whatsapp_recipient_id
    assert recipient.unreachable?, "no WhatsApp on the number: remembered"
    assert_equal :sms, result.fallback
    reminder_message(@conversation)
    assert @route.sms?
  end

  test "a workshop invitation goes as its template only once Meta approved it as utility, else by SMS" do
    invitation = create(:invitation_team_template, team: @conversation.team)
    template = create(:whatsapp_template, name: "invitation_atelier", template_key: "invitation_atelier", category: "marketing")
    at = Time.zone.local(2026, 12, 3, 14, 0)
    filled = invitation.fill({ atelier: "numérique", date: at.to_date.iso8601, debut: "14:00", fin: "16:00", lieu: REMINDER_PLACE })
    message = Message.new(conversation: @conversation, sender: @agent, status: :unsent, team_template: invitation,
      content: filled.content, fields: filled.words, event_at: filled.event_at)

    assert ChannelRouting.new(message).decide.sms?, "Meta filed it under marketing"

    template.update!(category: "utility")
    route = ChannelRouting.new(message).decide
    assert_equal "template", route.kind
    assert_equal template, route.whatsapp_template
    message.assign_attributes(channel: "whatsapp", phone_line: route.phone_line, whatsapp_template: template)
    message.save!

    assert_equal :accepted, submit(message).outcome
    payload = @client.calls.sole[:payload][:template]
    assert_equal "invitation_atelier", payload[:name]
    assert_equal %w[atelier date debut fin lieu], payload[:components].first[:parameters].map { |parameter| parameter[:parameter_name] }
  end

  test "our SMS don't reach the person and the template is paused: the composer says both" do
    @contact.update!(sms_refused_at: Time.current)
    @whatsapp_template.update!(status: "paused")

    reminder_message(@conversation)

    assert @route.blocked?
    assert_equal :reminder_unavailable, @route.reason
  end
end
