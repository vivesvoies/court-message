require "test_helper"

class MessagesHelperTest < ActionView::TestCase
  test "shows the status the provider reported" do
    assert_equal "Envoyé", message_status_label(build(:outbound_message, status: :delivered, claimed_at: Time.current))
    assert_equal "Message non distribué", message_status_label(build(:outbound_message, status: :undeliverable, claimed_at: Time.current))
    assert_equal "Reçu", message_status_label(build(:inbound_message))
  end

  test "shows a message waiting for confirmation as on its way, whatever its provider" do
    [ { status: :unsent }, { status: :submitted }, { status: :submitted, claimed_at: Time.current } ].each do |attributes|
      assert_equal "Envoi en cours…", message_status_label(build(:outbound_message, created_at: Time.current, **attributes)), attributes
    end
  end

  test "says a message was not confirmed once the window has passed" do
    old = (Message::DELIVERY_CONFIRMATION_WINDOW + 1.minute).ago
    [ { status: :unsent }, { status: :submitted }, { status: :submitted, claimed_at: old } ].each do |attributes|
      assert_equal "Envoi non confirmé", message_status_label(build(:outbound_message, created_at: old, **attributes)), attributes
    end
  end

  test "counts the window from the current attempt, so a retry starts it again" do
    message = build(:outbound_message, status: :submitted, created_at: 2.hours.ago,
                    provider_info: { "submission" => { "at" => 1.minute.ago.utc.iso8601 } })

    assert_equal "Envoi en cours…", message_status_label(message)
  end

  test "lets an open page switch a message to not confirmed when the window closes" do
    message = create(:outbound_message, status: :submitted)
    html = render(partial: "messages/message", locals: { message: })

    assert_includes html, 'data-controller="delivery-confirmation"'
    assert_includes html, message.delivery_unconfirmed_at.iso8601
    assert_includes html, "Envoi non confirmé"
  end

  test "does not schedule a switch for a message already settled or already unconfirmed" do
    settled = create(:outbound_message, status: :delivered)
    unconfirmed = create(:outbound_message, status: :submitted, created_at: 1.hour.ago)

    [ settled, unconfirmed ].each do |message|
      assert_not_includes render(partial: "messages/message", locals: { message: }), "delivery-confirmation"
    end
  end

  test "puts a warning icon before the statuses that need attention, and only those" do
    icon = "cm-icon-warning"
    warned = [ create(:outbound_message, status: :undeliverable), create(:outbound_message, status: :failed),
               create(:outbound_message, status: :submitted, created_at: 1.hour.ago) ]
    quiet = [ create(:outbound_message, status: :delivered), create(:inbound_message) ]

    warned.each do |message|
      html = render(partial: "messages/message", locals: { message: })
      assert_match(/<i class="[^"]*#{icon}[^"]*"(?![^>]* hidden=)[^>]*>/, html, message.status)
    end
    quiet.each { |message| assert_not_includes render(partial: "messages/message", locals: { message: }), icon, message.status }
  end

  test "keeps the icon hidden under a message on its way, for the switch to reveal" do
    html = render(partial: "messages/message", locals: { message: create(:outbound_message, status: :submitted) })

    assert_match(/<i class="[^"]*cm-icon-warning[^"]*"[^>]* hidden="hidden"/, html)
  end

  test "offers a retry under a message that was not delivered" do
    message = create(:outbound_message, status: :undeliverable)
    html = render(partial: "messages/message", locals: { message: })
    assert_includes html, "Message non distribué"
    assert_includes html, retry_message_path(message)
    assert_includes html, "↺ Réessayer"
  end

  test "offers no retry under a message on its way, unconfirmed or delivered" do
    [ create(:outbound_message, status: :submitted), create(:outbound_message, status: :submitted, created_at: 1.hour.ago),
      create(:outbound_message, status: :delivered) ].each do |message|
      assert_not_includes render(partial: "messages/message", locals: { message: }), "Réessayer"
    end
  end

  test "« Lu » once the person opened our WhatsApp message" do
    message = create(:outbound_message, channel: :whatsapp, status: :delivered, read_at: Time.current)

    assert_equal "Lu", message_status_label(message)
    assert_includes render(partial: "messages/message", locals: { message: }), "Message--read"
  end

  test "a WhatsApp send whose answer was lost offers « Réessayer » after 10 minutes, saying it may have gone" do
    message = create(:outbound_message, channel: :whatsapp, status: :unsent,
      provider_info: { "submission" => { "at" => 2.minutes.ago.utc.iso8601 } })

    html = render(partial: "messages/message", locals: { message: })

    assert_includes html, "Ce message est peut-être déjà parti."
    assert_includes html, 'data-controller="reveal"'
    assert_match(/<div class="Message__later" hidden="hidden"/, html, "hidden until the 10 minutes have passed")
    assert_includes html, retry_message_path(message)

    sms = create(:outbound_message, status: :unsent, provider_info: message.provider_info)
    assert_not_includes render(partial: "messages/message", locals: { message: sms }), "peut-être déjà parti", "an SMS has its own checks"
  end

  test "a WhatsApp message not confirmed may go by SMS, unless our SMS don't reach the person" do
    message = create(:outbound_message, channel: :whatsapp, status: :submitted, created_at: 20.minutes.ago)

    html = render(partial: "messages/message", locals: { message: })
    assert_includes html, send_by_sms_message_path(message)
    assert_includes html, "Le message WhatsApp pourra encore arriver."

    message.conversation.contact.update!(sms_refused_at: Time.current)
    assert_not_includes render(partial: "messages/message", locals: { message: message.reload }), send_by_sms_message_path(message)
  end

  test "a WhatsApp message Meta refused may go by SMS at once, beside « Réessayer »" do
    message = create(:outbound_message, channel: :whatsapp, status: :failed)

    html = render(partial: "messages/message", locals: { message: })

    assert_includes html, send_by_sms_message_path(message)
    assert_includes html, retry_message_path(message)
    assert_not_includes html, "pourra encore arriver"
  end

  test "says SMS took over from WhatsApp, and when the WhatsApp copy arrived too" do
    fallen = build(:outbound_message, channel: :sms, provider_info: { "whatsapp_fallback" => { "reason" => "person" } })
    assert_equal "WhatsApp n’a pas pu remettre ce message : il est parti par SMS.", message_channel_note(fallen)

    chosen = build(:outbound_message, channel: :sms, provider_info: { "whatsapp_fallback" => { "reason" => "agent" } })
    assert_nil message_channel_note(chosen), "the agent chose it: nothing to explain"

    arrived = Time.zone.local(2026, 11, 30, 10, 40)
    chosen.provider_info["whatsapp_arrived_at"] = arrived.utc.iso8601
    assert_equal "Arrivé aussi sur WhatsApp à 10 h 40.", message_channel_note(chosen)
  end

  test "offers no « Envoyer par SMS » for a file, and says why it waits" do
    text = create(:outbound_message, channel: :whatsapp, status: :failed)
    photo = create(:outbound_message, channel: :whatsapp, status: :failed, media_status: "attached",
      provider_info: { "whatsapp_fallback" => { "no_sms" => "media" } })

    assert whatsapp_sms_offer?(text)
    assert_not whatsapp_sms_offer?(photo)
    assert_equal "WhatsApp n’a pas pu envoyer ce fichier, qui ne part jamais par SMS. Cliquez sur « Réessayer » quand la personne vous aura écrit sur WhatsApp.", message_channel_note(photo)
  end

  test "counts SMS as the network bills them: 160 or 153 characters, 70 or 67 once one is outside the GSM alphabet" do
    assert_equal 1, sms_count("a" * 160)
    assert_equal 2, sms_count("a" * 161)
    assert_equal 1, sms_count("é" * 160), "é is in the GSM alphabet"
    assert_equal 2, sms_count("{" * 81), "an extension character counts twice"
    assert_equal 1, sms_count("î" * 70)
    assert_equal 2, sms_count("î" * 71)
    assert_equal 3, sms_count(TeamTemplate::STANDARD.first[:body].sub("{{date}}", "mardi 1er décembre").sub("{{heure}}", "14 h 30")
      .sub("{{conseiller}}", "Camille").sub("{{lieu}}", "au Pimms Médiation, 663 rue Neper à Nîmes"))
  end

  test "offers today, tomorrow and the next working days in one click" do
    chips = reminder_date_chips(today: Date.new(2026, 12, 5))

    assert_equal [ "Aujourd’hui", "lun. 7 déc.", "mar. 8 déc.", "mer. 9 déc.", "jeu. 10 déc.", "ven. 11 déc." ], chips.map(&:last),
      "a Saturday: Sunday is left out"
    assert_equal [ "Aujourd’hui", "Demain" ], reminder_date_chips(today: Date.new(2026, 12, 1)).first(2).map(&:last)
  end
end
