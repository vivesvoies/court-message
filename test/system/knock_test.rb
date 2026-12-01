require "application_system_test_case"
require_relative "../support/whatsapp_sends"

# Free text « par WhatsApp » when the window is closed: the composer's
# choices, the held bubble, the tap that releases it, and « Pas encore lu »
# with « Envoyer par SMS » a day later.
class KnockTest < ApplicationSystemTestCase
  include WhatsappSends

  SHOTS = ENV.fetch("SCREENSHOTS_DIR", nil)

  setup do
    @conversation = reminder_conversation(line: whatsapp_line(provider: "sms_gateway", sms_gateway: create(:sms_gateway)))
    @knock_template = create(:whatsapp_template, name: "reponse_en_attente", template_key: nil)
    @contact.update!(name: "Samira Haddad")
    sign_in @agent
    resize_window_to(1280, 1300)
  end

  def shot(name)
    return unless SHOTS

    page.execute_script("document.querySelector('.ConversationDetail__scroller')?.scrollTo(0, 1e6)")
    page.save_screenshot(File.join(SHOTS, "#{name}.png"))
  end

  test "free text by WhatsApp waits for the person's tap, then goes at once" do
    visit team_conversation_url(@conversation.team, @conversation)

    assert_selector ".MessageForm__modeles-title", text: "TEXTE LIBRE"
    assert_selector ".MessageForm__modele--free", text: "par SMS"
    shot "01-composer-choices"

    find(".MessageForm__modele--free", text: "par WhatsApp (la personne devra appuyer pour le lire)").click
    assert_selector ".MessageForm__knock", visible: true
    assert_selector ".MessageForm__channel[data-state=whatsapp]",
      text: "WhatsApp · la personne appuiera sur « Lire la réponse »"
    select "vos démarches", from: "Au sujet de"
    fill_in "message[content]", with: "Bonjour Madame Haddad, votre dossier CAF est complet : vous pouvez venir le déposer jeudi."
    shot "02-composer-knock"

    client = FakeClient.new
    WhatsappClient.stub(:new, client) do
      find("button[type=submit][title='Envoyer']").click
      assert_selector ".Message--outbound .Message__status-label", text: "En attente : la personne doit appuyer sur « Lire la réponse »"
    end
    assert_selector ".Message--outbound .Message__note", text: "Annoncé au sujet de « vos démarches »"
    assert_selector ".MessageForm__modeles", text: "Rappel de rendez-vous"
    held = Message.held.sole
    assert_equal "template", client.calls.sole[:payload][:type]
    shot "03-thread-held"

    release = FakeClient.new
    WhatsappClient.stub(:new, release) do
      receive_whatsapp(:message_button, context_id: held.attempts.sole.provider_message_id, from: "33639980041",
        bsuid: @recipient.bsuid, button_text: "Lire la r\\u00e9ponse", button_payload: "")
      assert_selector ".Message--inbound .Message__content", text: "Lire la réponse"
      assert_no_selector ".Message__status-label", text: /En attente/
    end
    assert_equal "text", release.calls.sole[:payload][:type]
    assert_selector ".Message--outbound .Message__status-label", text: "Envoi en cours…"
    assert_selector ".MessageForm__channel[data-state=whatsapp]", text: "WhatsApp"
    shot "04-thread-released"
  end

  test "« Insérer » on the list waits for the agent to pick how the words go" do
    create(:template, user: @agent, content: "Pensez à votre carte Vitale.")
    visit team_conversation_url(@conversation.team, @conversation)
    assert_selector ".MessageForm__modeles"

    within(".Template", text: "Pensez à votre carte Vitale.") { click_on "Insérer" }
    within(".Template", text: "Pensez à votre carte Vitale.") { click_on "Insérer" }

    assert_selector ".MessageForm__modeles-hint", text: "Votre texte est prêt : choisissez comment l’envoyer."
    assert_no_selector "textarea[name='message[content]']", visible: true
    find(".MessageForm__modele--free", text: /par WhatsApp/).click
    assert_field "message[content]", with: "Pensez à votre carte Vitale."
    assert_selector ".MessageForm__knock", visible: true
    assert_no_selector ".MessageForm__modeles-hint"
  end

  test "not tapped after a day: « Pas encore lu », and « Envoyer par SMS » sends it once" do
    held = held_message(@conversation, subject: "votre rendez-vous")
    WhatsappProvider.new(client: FakeClient.new).submit(held)
    held.reload.update_columns(provider_info: held.provider_info.deep_merge("held" => { "knocked_at" => 25.hours.ago.utc.iso8601 }))

    visit team_conversation_url(@conversation.team, @conversation)

    assert_selector ".Message__status-label", text: "Pas encore lu : la personne n’a pas appuyé sur le bouton"
    shot "05-thread-untapped"
    click_on "Envoyer par SMS"
    assert_no_selector ".Message__status-label", text: /Pas encore lu/
    assert held.reload.sms_channel?
    assert_equal [ held ], @line.sms_gateway.claim_messages!.to_a
  end
end
