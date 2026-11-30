require "test_helper"
require_relative "../support/whatsapp_webhooks"

class WhatsappInboundMessageTest < ActionMailer::TestCase
  include WhatsappWebhooks

  setup do
    @team = create(:team)
    @line = whatsapp_line(inbound_team: @team)
    @admin = create(:user, role: :super_admin)
  end

  def message_for(wamid) = Message.find_by(provider_message_id: wamid)

  # Routing

  test "files a message from a known contact in its conversation, unread, and links the contact to the person" do
    contact = create(:contact, :with_conversation, team: @team, phone: "+33639980041")
    contact.conversation.update!(read: true)

    receive_whatsapp(:message_text, wamid: "wamid.known", body: "Je serai en retard")

    message = message_for("wamid.known")
    assert_equal contact.conversation, message.conversation
    assert message.inbound_status?
    assert message.whatsapp_channel?
    assert_equal @line, message.phone_line
    assert_equal "Je serai en retard", message.content
    assert_not contact.conversation.reload.read
    assert_equal WhatsappRecipient.find_by!(bsuid: "FR.1349120865530274191"), contact.reload.whatsapp_recipient
  end

  test "puts an unknown sender in the reception team's « Expéditeurs inconnus », with their WhatsApp name kept" do
    receive_whatsapp(:message_text, wamid: "wamid.unknown", from: "33639980042", name: "Samira H.")

    contact = message_for("wamid.unknown").sender
    assert_equal @team, contact.team
    assert contact.unidentified?
    assert_equal "+33639980042", contact.phone
    assert_equal "Samira H.", contact.whatsapp_recipient.profile_name
  end

  test "emails super admins a message from an unknown sender on a line without a reception team" do
    @line.update!(inbound_team: nil)

    assert_emails(1) do
      assert_no_difference -> { Message.count } do
        receive_whatsapp(:message_text, from: "33639980043", body: "Bonjour")
      end
    end
    assert_match "Message WhatsApp", ActionMailer::Base.deliveries.last.subject
    assert WhatsappEvent.last.processed?
  end

  test "leaves the message in its event when nobody can be emailed, for the sweep to try again" do
    @line.update!(inbound_team: nil)
    @admin.destroy!

    event = receive_whatsapp(:message_text, from: "33639980043")

    assert_not event.processed?
    assert_match "NoRecipient", event.error
  end

  test "finds the person by their BSUID before their number" do
    recipient = create(:whatsapp_recipient, phone_line: @line, bsuid: "FR.777", phone: "+33639980050")
    linked = create(:contact, team: @team, phone: "+33639980050", whatsapp_recipient: recipient)
    create(:contact, team: create(:team, phone_line: @line), phone: "+33639980051")

    receive_whatsapp(:message_text, wamid: "wamid.bsuid", bsuid: "FR.777", from: "33639980051")

    assert_equal linked, message_for("wamid.bsuid").sender
  end

  test "takes a message from a person WhatsApp shows without a number, by their BSUID" do
    recipient = create(:whatsapp_recipient, phone_line: @line, bsuid: "FR.888", phone: nil)
    contact = create(:contact, team: @team, phone: "+33639980060", whatsapp_recipient: recipient)

    receive_whatsapp(:message_username, wamid: "wamid.username", bsuid: "FR.888")

    assert_equal contact, message_for("wamid.username").sender
  end

  test "emails super admins a message from an unknown person without a number" do
    assert_emails(1) do
      assert_no_difference -> { Message.count } do
        receive_whatsapp(:message_username, bsuid: "FR.999", name: "Pablo M.")
      end
    end
    assert_match "n’affiche pas son numéro", ActionMailer::Base.deliveries.last.text_part&.body.to_s.presence || ActionMailer::Base.deliveries.last.body.to_s
    assert WhatsappRecipient.exists?(bsuid: "FR.999", phone: nil)
  end

  test "ignores a message from a person their team blocked, and still records it on the person" do
    create(:contact, team: @team, phone: "+33639980044", blocked_at: Time.current)

    assert_no_difference -> { Message.count } do
      receive_whatsapp(:message_text, from: "33639980044")
    end
    assert WhatsappRecipient.find_by!(phone: "+33639980044").last_inbound_at
  end

  # The person

  test "takes a first message as the person's agreement, and keeps an advisor's earlier one" do
    receive_whatsapp(:message_text, from: "33639980045", bsuid: "FR.45", timestamp: 1.hour.ago.to_i)
    recipient = WhatsappRecipient.find_by!(bsuid: "FR.45")
    assert_equal "message", recipient.opt_in_source
    assert_in_delta 1.hour.ago, recipient.opted_in_at, 2.seconds

    advisor = create(:user)
    ticked = create(:whatsapp_recipient, phone_line: @line, bsuid: "FR.46", phone: "+33639980046",
      opted_in_at: 2.days.ago, opt_in_source: "desk", opted_in_by: advisor)
    receive_whatsapp(:message_text, from: "33639980046", bsuid: "FR.46")
    assert_equal "desk", ticked.reload.opt_in_source
  end

  test "adopts the BSUID of a person known by their number only" do
    recipient = create(:whatsapp_recipient, phone_line: @line, bsuid: nil, phone: "+33639980047")

    assert_no_difference -> { WhatsappRecipient.count } do
      receive_whatsapp(:message_text, from: "33639980047", bsuid: "FR.47")
    end
    assert_equal "FR.47", recipient.reload.bsuid
  end

  test "gives a number seen under another BSUID its own person: an agreement never passes to a stranger" do
    previous = create(:whatsapp_recipient, phone_line: @line, bsuid: "FR.old", phone: "+33639980048",
      opted_in_at: 1.month.ago, opt_in_source: "message")

    receive_whatsapp(:message_text, from: "33639980048", bsuid: "FR.new")

    newcomer = WhatsappRecipient.find_by!(bsuid: "FR.new")
    assert_not_equal previous, newcomer
    assert_nil newcomer.phone
    assert_equal "FR.old", previous.reload.bsuid
  end

  test "only moves the person's last message forward: a late retry neither shortens the window nor renames them" do
    receive_whatsapp(:message_text, from: "33639980049", bsuid: "FR.49", timestamp: 10.minutes.ago.to_i, name: "Samira Haddad")
    receive_whatsapp(:message_text, from: "33639980049", bsuid: "FR.49", timestamp: 3.hours.ago.to_i, name: "Sam")

    recipient = WhatsappRecipient.find_by!(bsuid: "FR.49")
    assert_in_delta 10.minutes.ago, recipient.last_inbound_at, 2.seconds
    assert_equal "Samira Haddad", recipient.profile_name
  end

  test "clears a failure recorded before the message, never one recorded after it" do
    recipient = create(:whatsapp_recipient, phone_line: @line, bsuid: "FR.52", phone: "+33639980052", unreachable_at: 1.hour.ago)

    receive_whatsapp(:message_text, from: "33639980052", bsuid: "FR.52", timestamp: 2.hours.ago.to_i)
    assert recipient.reload.unreachable?

    receive_whatsapp(:message_text, from: "33639980052", bsuid: "FR.52", timestamp: 1.minute.ago.to_i)
    assert_not recipient.reload.unreachable?
  end

  # Idempotency

  test "creates nothing for a message already received" do
    receive_whatsapp(:message_text, wamid: "wamid.twice")

    assert_no_difference %w[Message.count Contact.count WhatsappRecipient.count] do
      event = receive_whatsapp(:message_text, wamid: "wamid.twice", timestamp: 1.minute.from_now.to_i)
      assert event.processed?
    end
  end

  test "keeps the other items of a webhook when one fails, and names the one that did" do
    payload = JSON.parse(whatsapp_payload(:message_text, wamid: "wamid.first"))
    broken = JSON.parse(whatsapp_payload(:message_text, wamid: "", from: "33639980053"))
    payload["entry"][0]["changes"][0]["value"]["messages"] << broken["entry"][0]["changes"][0]["value"]["messages"][0]
    event = WhatsappEvent.record!(payload)

    assert_not WhatsappWebhook.process(event.id)

    assert message_for("wamid.first")
    assert_match "item 1 (message)", event.reload.error
    assert_not event.processed?
  end

  test "never emails a forwarded message twice when its event is read again" do
    @line.update!(inbound_team: nil)
    payload = JSON.parse(whatsapp_payload(:message_text, wamid: "wamid.forwarded", from: "33639980054"))
    broken = JSON.parse(whatsapp_payload(:message_text, wamid: "", from: "33639980055"))
    payload["entry"][0]["changes"][0]["value"]["messages"] << broken["entry"][0]["changes"][0]["value"]["messages"][0]
    event = WhatsappEvent.record!(payload)

    assert_emails(1) do
      2.times { WhatsappWebhook.process(event.id) }
    end
    assert_equal [ "message:wamid.forwarded" ], event.reload.handled_items
  end

  test "leaves an event another process is working on alone" do
    event = WhatsappEvent.record!(JSON.parse(whatsapp_payload(:message_text)))
    # Another session, as the sweep or a second request would be.
    settings = ActiveRecord::Base.lease_connection.raw_connection.conninfo_hash.reject { |_, value| value.blank? }
    other = PG.connect(settings)
    other.exec("SELECT pg_advisory_lock(#{WhatsappWebhook::LOCK_NAMESPACE}, #{event.id})")

    assert_no_difference -> { Message.count } do
      assert_not WhatsappWebhook.process(event.id)
    end
  ensure
    other&.close
  end

  test "does not process an event twice" do
    event = receive_whatsapp(:message_text)

    assert_not WhatsappWebhook.process(event.id)
  end

  # Types

  test "shows a tap on a reminder's button as the person's words, keeping the reminder it answers" do
    receive_whatsapp(:message_button, wamid: "wamid.tap", context_id: "wamid.reminder-1")

    message = message_for("wamid.tap")
    assert_equal "Je confirme", message.content
    assert_equal "wamid.reminder-1", message.provider_info.dig("message", "context", "id")
    assert_equal "confirm", message.provider_info.dig("message", "button", "payload")
  end

  test "shows a reply button's title" do
    receive_whatsapp(:message_interactive, wamid: "wamid.reply", context_id: "wamid.question")

    message = message_for("wamid.reply")
    assert_equal "Je ne pourrai pas", message.content
    assert_equal "decline", message.provider_info.dig("message", "interactive", "button_reply", "id")
  end

  test "shows media as on their way, and keeps their ids for the fetch" do
    receive_whatsapp(:message_image, wamid: "wamid.image")
    receive_whatsapp(:message_audio, wamid: "wamid.audio")
    receive_whatsapp(:message_document, wamid: "wamid.document")

    assert_equal "Photo en cours de réception… Légende\u00a0: «\u00a0Mon attestation\u00a0»", message_for("wamid.image").content
    assert_equal "1003383421387256", message_for("wamid.image").provider_info.dig("message", "image", "id")
    assert_equal "Message vocal en cours de réception…", message_for("wamid.audio").content
    assert_equal "Document en cours de réception\u00a0: avis-imposition.pdf", message_for("wamid.document").content
    assert message_for("wamid.document").media_pending?
  end

  test "refuses files other than photos and PDF, saying what came" do
    payload = whatsapp_payload(:message_document, wamid: "wamid.docx").sub("avis-imposition.pdf", "cv.docx")
      .sub("application/pdf", "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
    WhatsappWebhook.process(WhatsappEvent.record!(JSON.parse(payload)).id)

    assert_equal "Fichier non accepté (cv.docx)\u00a0: demandez un PDF ou une photo.", message_for("wamid.docx").content
  end

  test "shows a placeholder for what it can't show" do
    receive_whatsapp(:message_sticker, wamid: "wamid.sticker")
    receive_whatsapp(:message_unsupported, wamid: "wamid.unsupported")

    assert_equal "Message d’un type non pris en charge (autocollant).", message_for("wamid.sticker").content
    assert_equal "Message d’un type non pris en charge.", message_for("wamid.unsupported").content
  end

  test "logs a change of number without applying it" do
    assert_no_difference %w[Message.count WhatsappRecipient.count] do
      event = receive_whatsapp(:message_system)
      assert event.processed?
    end
  end
end
