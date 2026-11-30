require "test_helper"
require_relative "../support/whatsapp_sends"

# A reminder written from a team's modèle in the composer: its form, its
# preview, and how it is sent.
class MessagesReminderControllerTest < ActionDispatch::IntegrationTest
  include WhatsappSends

  setup do
    travel_to Time.zone.local(2026, 12, 1, 8, 0)
    @conversation = reminder_conversation
    sign_in(@agent)
  end

  teardown { travel_back }

  def fields(**overrides)
    { date: "2026-12-01", heure: "14:30", conseiller: "Camille", lieu: REMINDER_PLACE }.merge(overrides)
  end

  def send_reminder(client: FakeClient.new, team_template: @team_template, **overrides)
    WhatsappClient.stub(:new, client) do
      post messages_url, params: { message: { conversation_id: @conversation.id, team_template_id: team_template.id,
                                              content: "ignored", fields: fields(**overrides) } }, as: :turbo_stream
    end
    Message.where(conversation: @conversation).order(:id).last
  end

  test "sends the reminder rendered from its fields, on WhatsApp with its template, never the browser's text" do
    client = FakeClient.new
    message = send_reminder(client:)

    assert_response :success
    assert_equal "Pimms Médiation Nîmes : vous avez rendez-vous mardi 1er décembre à 14 h 30 avec Camille, #{REMINDER_PLACE}. " \
      "Si vous ne pouvez pas venir, prévenez-nous en répondant à ce message.", message.content
    assert_equal @team_template, message.team_template
    assert_equal @whatsapp_template, message.whatsapp_template
    assert_equal Time.zone.local(2026, 12, 1, 14, 30), message.event_at
    assert_equal "mardi 1er décembre", message.fields["date"]
    assert message.whatsapp_channel?
    assert_equal "template", client.calls.sole[:payload][:type]
  end

  test "by SMS, the same words, when WhatsApp can't carry it" do
    @contact.update!(preferred_channel: "sms")
    client = FakeClient.new

    message = send_reminder(client:)

    assert message.sms_channel?
    assert_nil message.whatsapp_template
    assert_match "mardi 1er décembre à 14 h 30", message.content
    assert_empty client.calls
  end

  test "a missing or wrong field sends nothing and says what to fix" do
    assert_no_difference("Message.count") { send_reminder(conseiller: "", heure: "07:00") }

    assert_response :unprocessable_entity
    assert_match "Indiquez le conseiller.", flash[:notice]
    assert_match "Ce rendez-vous est déjà passé", flash[:notice]
  end

  test "another team's modèle is out of reach" do
    other = create(:team_template, team: create(:team))

    assert_no_difference("Message.count") do
      assert_raises(ActiveRecord::RecordNotFound) { send_reminder(team_template: other) }
    end
    sign_in(@agent)
    assert_raises(ActiveRecord::RecordNotFound) do
      get reminder_messages_url(conversation_id: @conversation.id, team_template_id: other.id)
    end
  end

  test "a conversation of another team is out of reach" do
    sign_in(create(:user))

    get reminder_messages_url(conversation_id: @conversation.id, team_template_id: @team_template.id)
    assert_response :forbidden
    get reminder_preview_messages_url(conversation_id: @conversation.id, team_template_id: @team_template.id)
    assert_response :forbidden
  end

  test "the form offers the dates in one click, the team's members and places, and last time's choices" do
    send_reminder

    get reminder_messages_url(conversation_id: @conversation.id, team_template_id: @team_template.id)

    assert_response :success
    assert_select "button.ReminderForm__chip", text: "Aujourd’hui"
    assert_select "button.ReminderForm__chip", text: "Demain"
    assert_select "button.ReminderForm__chip", text: "jeu. 3 déc."
    assert_select "input[type=date][name='message[fields][date]']"
    assert_select "input[type=time][name='message[fields][heure]']"
    assert_select "select[name='message[fields][conseiller]'] option[selected]", text: "Camille"
    assert_select "select[name='message[fields][lieu]'] option[selected]", text: REMINDER_PLACE
  end

  test "the preview is the text as it will be sent, with its buttons and its channel line" do
    get reminder_preview_messages_url(conversation_id: @conversation.id, team_template_id: @team_template.id,
      message: { fields: fields })

    assert_response :success
    assert_select ".ReminderForm__preview-text", text: /vous avez rendez-vous mardi 1er décembre à 14 h 30 avec Camille/
    assert_select ".ReminderForm__button", text: "Appeler le Pimms"
    assert_select ".ReminderForm__channel[data-state=whatsapp]", text: /WhatsApp · modèle « Rappel de rendez-vous »/

    @whatsapp_template.update!(status: "paused")
    get reminder_preview_messages_url(conversation_id: @conversation.id, team_template_id: @team_template.id,
      message: { fields: fields })
    assert_select ".ReminderForm__channel[data-state=sms]", text: /SMS · 3 SMS/
    assert_select ".ReminderForm__channel", text: /WhatsApp est momentanément indisponible pour ce modèle : ce rappel partira par SMS\./
    assert_select ".ReminderForm__button", count: 0
  end

  test "inside the window the preview says WhatsApp, with the reply buttons only" do
    @recipient.update!(last_inbound_at: 1.hour.ago)

    get reminder_preview_messages_url(conversation_id: @conversation.id, team_template_id: @team_template.id, message: { fields: fields })

    assert_select ".ReminderForm__channel[data-state=whatsapp]", text: /\A\s*WhatsApp\s*\z/
    assert_select ".ReminderForm__button", count: 2
  end

  test "the composer opens on the team's modèles when the window is closed and we start on WhatsApp" do
    get new_message_url(conversation_id: @conversation.id)
    assert_select ".MessageForm__modeles:not([hidden])"
    assert_select "textarea[hidden][disabled]"
    assert_select ".MessageForm__modele", text: /Rappel de rendez-vous/
    assert_select ".MessageForm__modele--free", text: "Texte libre, par SMS"

    @recipient.update!(last_inbound_at: 1.hour.ago)
    get new_message_url(conversation_id: @conversation.id)
    assert_select ".MessageForm__modeles[hidden]"
    assert_select "textarea:not([hidden])"

    @recipient.update!(last_inbound_at: 2.days.ago)
    @contact.update!(preferred_channel: "sms")
    get new_message_url(conversation_id: @conversation.id)
    assert_select ".MessageForm__modeles[hidden]", 1, "a person we text: the text box first, the modèles one click away"
  end

  test "the same form sent twice sends the reminder once" do
    client = FakeClient.new
    token = SecureRandom.uuid
    WhatsappClient.stub(:new, client) do
      2.times do
        post messages_url, params: { message: { conversation_id: @conversation.id, team_template_id: @team_template.id,
                                                client_token: token, fields: fields } }, as: :turbo_stream
      end
    end

    assert_equal 1, Message.where(team_template: @team_template).count
    assert_equal 1, client.calls.size
  end
end
