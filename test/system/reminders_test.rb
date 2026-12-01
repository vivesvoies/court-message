require "application_system_test_case"
require_relative "../support/whatsapp_sends"

# A reminder from the composer: the team's modèles, the form, its preview,
# the bubble with its buttons, and the person's tap above it.
class RemindersTest < ApplicationSystemTestCase
  include WhatsappSends

  SHOTS = ENV.fetch("SCREENSHOTS_DIR", nil)

  setup do
    @conversation = reminder_conversation
    @contact.update!(name: "Samira Haddad")
    sign_in @agent
    resize_window_to(1280, 1300)
  end

  def shot(name)
    return unless SHOTS

    page.execute_script("document.querySelector('.ConversationDetail__scroller')?.scrollTo(0, 1e6)")
    page.save_screenshot(File.join(SHOTS, "#{name}.png"))
  end

  def set_field(name, value)
    page.execute_script(<<~JS, name, value)
      const input = document.querySelector(`[name="${arguments[0]}"]`)
      input.value = arguments[1]
      input.dispatchEvent(new Event("input", { bubbles: true }))
    JS
  end

  test "the composer opens on the modèles, the form previews the exact text, and the tap shows above its reminder" do
    visit team_conversation_url(@conversation.team, @conversation)

    assert_selector ".MessageForm__modeles", text: "Rappel de rendez-vous"
    assert_no_selector "textarea[name='message[content]']", visible: true
    shot "01-composer-modeles"

    find(".MessageForm__modele", text: "Rappel de rendez-vous").click
    assert_selector ".ReminderForm", text: "Rappel de rendez-vous"
    click_on "Demain"
    set_field "message[fields][heure]", "14:30"
    select "Camille", from: "Conseiller"
    select REMINDER_PLACE, from: "Lieu"

    tomorrow = TeamTemplate.date_in_words(Time.zone.tomorrow)
    assert_selector ".ReminderForm__preview-text", text: "vous avez rendez-vous #{tomorrow} à 14 h 30 avec Camille, #{REMINDER_PLACE}."
    assert_selector ".ReminderForm__channel[data-state=whatsapp]", text: "WhatsApp · modèle « Rappel de rendez-vous »"
    assert_selector ".ReminderForm__button", text: "Je confirme"
    shot "02-reminder-form"

    client = FakeClient.new
    WhatsappClient.stub(:new, client) do
      find("button[type=submit][title='Envoyer']").click
      assert_selector ".Message--outbound .Message__buttons", text: "Je ne pourrai pas"
    end
    assert_selector ".MessageForm__modeles", text: "Rappel de rendez-vous"
    reminder = Message.where(team_template: @team_template).sole
    assert reminder.whatsapp_channel?
    assert_equal "template", client.calls.sole[:payload][:type]

    receive_whatsapp(:message_button, context_id: reminder.attempts.sole.provider_message_id, from: "33639980041",
      bsuid: @recipient.bsuid)
    assert_selector ".Message--inbound .Message__quote", text: "En réponse à :"
    assert_selector ".Message--inbound .Message__content", text: "Je confirme"
    # The tap opened the window: the composer leaves the modèles for the text box, on WhatsApp.
    assert_selector "textarea[name='message[content]']"
    assert_selector ".MessageForm__channel[data-state=whatsapp]", text: "WhatsApp"
    assert_no_selector ".MessageForm__modeles"
    shot "03-thread-tap"

    # The tap opened the window: free text on WhatsApp, the modèles a click away.
    visit team_conversation_url(@conversation.team, @conversation)
    assert_selector "textarea[name='message[content]']"
    find("button[title='Modèles de l’équipe et texte libre']").click
    find(".MessageForm__modele", text: "Rappel de rendez-vous").click
    assert_selector ".ReminderForm__channel[data-state=whatsapp]", text: /\A\s*WhatsApp\s*\z/
    click_on "Texte libre"
    assert_selector "textarea[name='message[content]']"
    assert_no_selector ".ReminderForm"
  end

  test "a reminder SMS took over, and the one WhatsApp could not deliver in time" do
    reminder = reminder_message(@conversation)
    WhatsappProvider.new(client: FakeClient.new).submit(reminder)
    late = reminder_message(@conversation, at: 2.hours.from_now)
    WhatsappProvider.new(client: FakeClient.new).submit(late)
    WhatsappFallback.take_over!(reminder.reload, attempt: reminder.attempts.sole, reason: :expired)
    receive_whatsapp(:status, wamid: reminder.attempts.sole.provider_message_id, status: "delivered", category: "utility", billable: true)
    WhatsappFallback.give_up!(late.reload, attempt: late.attempts.sole, reason: :too_late)
    @contact.update!(preferred_channel: "sms")

    visit team_conversation_url(@conversation.team, @conversation)

    assert_selector ".Message__note", text: /Arrivé aussi sur WhatsApp à \d+ h \d\d\./
    assert_selector ".Message__note", text: "Rappel non remis avant le rendez-vous."
    shot "04-thread-fallbacks"
    find("button[title='Modèles de l’équipe et texte libre']").click
    find(".MessageForm__modele", text: "Rappel de rendez-vous").click
    assert_selector ".ReminderForm__channel[data-state=sms]", text: "SMS · 3 SMS"
    shot "05-reminder-form-by-sms"
  end
end
