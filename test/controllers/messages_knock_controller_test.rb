require "test_helper"
require_relative "../support/whatsapp_sends"

# Free text « par WhatsApp » from the composer when the window is closed:
# the choices offered, the held message, and « Envoyer par SMS » when
# nobody tapped for a day.
class MessagesKnockControllerTest < ActionDispatch::IntegrationTest
  include WhatsappSends

  setup do
    travel_to Time.zone.local(2026, 12, 1, 9, 0)
    @conversation = knock_conversation(line: whatsapp_line(provider: "sms_gateway", sms_gateway: create(:sms_gateway)))
    @agent = create(:user, name: "Camille Durand", teams: [ @conversation.team ])
    sign_in(@agent)
  end

  teardown { travel_back }

  def send_knock(client: FakeClient.new, content: "Votre dossier est complet.", subject: "votre rendez-vous", **extra)
    WhatsappClient.stub(:new, client) do
      post messages_url, params: { message: { conversation_id: @conversation.id, content:, knock: "1", knock_subject: subject, **extra } },
        as: :turbo_stream
    end
    Message.where(conversation: @conversation).order(:id).last
  end

  def composer
    get new_message_url(conversation_id: @conversation.id)
    assert_response :success
  end

  test "the composer opens on the choices: free text by SMS, or by WhatsApp behind a knock, with its subject" do
    composer

    assert_select ".MessageForm__modeles:not([hidden])"
    assert_select ".MessageForm__modeles-title", text: "Texte libre"
    assert_select ".MessageForm__modele--free[data-action='message-box#freeText']", text: "par SMS"
    assert_select ".MessageForm__modele--free[data-action='message-box#knockText']", text: "par WhatsApp (la personne devra appuyer pour le lire)"
    assert_select ".MessageForm__knock[hidden] select[name='message[knock_subject]'][disabled]" do
      assert_select "option", count: WhatsappKnock::SUBJECTS.size
      assert_select "option[selected]", text: "votre accompagnement"
    end
    assert_select "input[name='message[knock]'][disabled]"
    assert_select "[data-message-box-target=knockChannel][hidden]",
      text: /la personne devra appuyer sur « Lire la réponse » pour lire votre message/
  end

  test "a person our SMS don't reach: only « par WhatsApp »" do
    @contact.update!(sms_refused_at: Time.current)
    composer

    assert_select ".MessageForm__modele--free", count: 1
    assert_select ".MessageForm__modele--free", text: /par WhatsApp/
  end

  test "neither works: free text as before, greyed out with why, and « Envoyer quand même »" do
    @contact.update!(sms_refused_at: Time.current)
    @knock_template.update!(category: "marketing")
    composer

    assert_select ".MessageForm__knock", count: 0
    assert_select "[data-message-box-target=knockChannel]", count: 0
    assert_select ".MessageForm__channel-text--blocked", text: /Envoi impossible/
  end

  test "WhatsApp is offered only when we start with the person there, and Meta approved a knock as utility" do
    { -> { @contact.update!(preferred_channel: "sms") } => "a person we text",
      -> { @knock_template.update!(status: "pending") } => "a knock Meta has not approved",
      -> { @knock_template.update!(category: "marketing") } => "a knock Meta filed as marketing",
      -> { @recipient.update!(unreachable_at: Time.current) } => "a number without WhatsApp" }.each do |change, why|
      Contact.where(id: @contact.id).update_all(preferred_channel: nil)
      @knock_template.update!(status: "approved", category: "utility")
      @recipient.update!(unreachable_at: nil)
      change.call
      composer
      assert_select ".MessageForm__knock", { count: 0 }, why
    end
  end

  test "the window open: free text on WhatsApp, no knock" do
    @recipient.update!(last_inbound_at: 1.hour.ago)
    composer

    assert_select ".MessageForm__knock", count: 0
    client = FakeClient.new
    message = send_knock(client:)
    assert_not message.held?
    assert_equal "text", client.calls.sole[:payload][:type]
  end

  test "sends the knock and holds the words, with the subject chosen" do
    client = FakeClient.new
    message = send_knock(client:)

    assert_response :success
    assert message.held?
    assert message.whatsapp_channel?
    assert_equal "votre rendez-vous", message.knock_info["subject"]
    assert_equal "votre rendez-vous", client.calls.sole[:payload][:template][:components].first[:parameters].first[:text]

    get team_conversation_url(@conversation.team, @conversation)
    assert_select ".Message__status-label", text: "En attente : la personne doit appuyer sur « Lire la réponse »"
    assert_select ".Message__note", text: "Annoncé au sujet de « votre rendez-vous »"
    assert_select ".Message__later[hidden] a", text: "Envoyer par SMS"
  end

  test "a subject outside the list becomes the default" do
    send_knock(subject: "<script>")

    assert_equal "votre accompagnement", Message.last.knock_info["subject"]
  end

  test "the same form sent twice knocks once" do
    client = FakeClient.new
    token = SecureRandom.uuid
    2.times { send_knock(client:, client_token: token) }

    assert_equal 1, Message.where(conversation: @conversation).count
    assert_equal 1, client.calls.size
  end

  test "« Envoyer par SMS » only once nobody tapped for a day, and once" do
    message = send_knock
    post send_by_sms_message_url(message), as: :turbo_stream
    assert_response :unprocessable_entity
    assert message.reload.held?

    travel 25.hours
    get team_conversation_url(@conversation.team, @conversation)
    assert_select ".Message__status-label", text: "Pas encore lu : la personne n’a pas appuyé sur le bouton"
    assert_select ".Message__later:not([hidden]) a", text: "Envoyer par SMS"

    post send_by_sms_message_url(message), as: :turbo_stream
    assert_response :success
    post send_by_sms_message_url(message), as: :turbo_stream
    assert_response :unprocessable_entity

    assert message.reload.sms_channel?
    assert_equal [ message ], @line.sms_gateway.claim_messages!.to_a
  end

  test "« Envoyer par SMS » works for a message that waits behind another one's knock" do
    client = FakeClient.new
    first = send_knock(client:, content: "Premier message")
    second = send_knock(client:, content: "Second message")
    assert_equal 1, client.calls.size
    travel 25.hours

    post send_by_sms_message_url(second), as: :turbo_stream

    assert_response :success
    assert second.reload.sms_channel?
    assert first.reload.held?
  end

  test "a knock whose answer was lost is settled once SMS took over every word behind it" do
    message = send_knock(client: FakeClient.new(:undetermined))
    attempt = message.attempts.sole
    assert attempt.pending?
    travel 25.hours

    post send_by_sms_message_url(message), as: :turbo_stream

    assert message.reload.sms_channel?
    assert_equal "abandoned", attempt.reload.status
  end

  test "a tap that came first wins over « Envoyer par SMS »" do
    message = send_knock
    travel 25.hours
    WhatsappKnock.release!(@recipient)

    post send_by_sms_message_url(message), as: :turbo_stream

    assert_response :unprocessable_entity
    assert message.reload.whatsapp_channel?
  end

  test "no « Envoyer par SMS » for a person our SMS don't reach" do
    @contact.update!(sms_refused_at: Time.current)
    message = send_knock
    travel 25.hours

    get team_conversation_url(@conversation.team, @conversation)
    assert_select ".Message__later a", { text: "Envoyer par SMS", count: 0 }
    post send_by_sms_message_url(message), as: :turbo_stream
    assert_response :unprocessable_entity
  end

  test "another team's agent can't send it by SMS" do
    message = send_knock
    travel 25.hours
    sign_in(create(:user, teams: [ create(:team) ]))

    post send_by_sms_message_url(message), as: :turbo_stream

    assert message.reload.held?
  end
end
