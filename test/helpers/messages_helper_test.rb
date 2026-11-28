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
end
