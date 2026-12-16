require "test_helper"

class InboundMessagesServiceTest < ActionMailer::TestCase
  setup do
    @team = create(:team)
    @line = create(:gateway_phone_line, inbound_team: @team)
    @admin = create(:user, role: :super_admin)
  end

  def receive(from:, text: "Bonjour", line: @line)
    service = InboundMessagesService.new({ from:, text: }, phone_line: line)
    [ service.call, service ]
  end

  test "files an SMS from a known contact in its conversation, unread" do
    contact = create(:contact, :with_conversation, team: @team)
    contact.conversation.update!(read: true)

    outcome, service = receive(from: contact.phone)

    assert_equal :saved, outcome
    assert_equal contact.conversation, service.message.conversation
    assert service.message.inbound_status?
    assert_not contact.conversation.reload.read
  end

  test "finds the contact whatever the number's format" do
    contact = create(:contact, team: @team, phone: "+33639980001")

    _, service = receive(from: "06 39 98 00 01")

    assert_equal contact, service.message.sender
  end

  test "creates an unnamed contact in the line's reception team for an unknown number" do
    outcome, service = receive(from: "+33639980002")

    assert_equal :saved, outcome
    contact = service.message.sender
    assert_equal @team, contact.team
    assert contact.inbound_origin?
    assert contact.unidentified?
    assert_equal "+33639980002", contact.phone
  end

  test "files later SMS from the same unknown number in the same conversation" do
    _, first = receive(from: "+33639980002")
    _, second = receive(from: "+33639980002", text: "Encore moi")

    assert_equal first.message.conversation, second.message.conversation
    assert_equal 1, @team.contacts.count
  end

  test "ignores an SMS from a blocked number" do
    contact = create(:contact, :with_conversation, team: @team)
    contact.block!(by: @admin)

    assert_no_difference("Message.count") { assert_equal :ignored, receive(from: contact.phone).first }
  end

  test "emails super admins an SMS from a sender that is not a person" do
    [ "2050", "Free Mobile" ].each do |sender|
      assert_no_difference([ "Message.count", "Contact.count" ]) do
        assert_emails(1) { assert_equal :forwarded, receive(from: sender).first }
      end
    end
    assert_equal [ @admin.email ], ActionMailer::Base.deliveries.last.to
    assert_includes ActionMailer::Base.deliveries.last.body.to_s, "Free Mobile"
  end

  test "files an SMS from a named sender in its conversation, unread, without emailing it" do
    immersion = create(:contact, :named_sender, team: @team)

    outcome, service = nil
    assert_no_difference("Contact.count") do
      assert_emails(0) { outcome, service = receive(from: "ImmerFacile", text: "Une demande d’immersion vous attend") }
    end

    assert_equal :saved, outcome
    assert_equal immersion, service.message.sender
    assert_not immersion.conversation.read
    assert_equal "Une demande d’immersion vous attend", immersion.conversation.messages.last.content
  end

  test "ignores an SMS from a named sender its team blocked" do
    create(:contact, :named_sender, team: @team).block!(by: @admin)

    assert_no_difference("Message.count") do
      assert_emails(0) { assert_equal :ignored, receive(from: "ImmerFacile").first }
    end
  end

  test "emails super admins an unknown number on a line without a reception team" do
    @line.update!(inbound_team: nil)

    assert_no_difference("Contact.count") do
      assert_emails(1) { assert_equal :forwarded, receive(from: "+33639980002").first }
    end
  end

  test "refuses to acknowledge an SMS it has nobody to forward to" do
    @admin.update!(role: :user)

    assert_raises(SystemMessagesMailer::NoRecipient) { receive(from: "2050") }
  end

  test "dates the forwarded SMS in Paris time" do
    service = InboundMessagesService.new({ from: "2050", text: "Bonjour", received_at: "2026-11-28T09:15:00Z" }, phone_line: @line)

    service.call

    assert_includes ActionMailer::Base.deliveries.last.body.to_s, "28/11/2026 à 10:15"
  end

  test "an SMS from a number one team blocked reaches another team that knows it" do
    blocked = create(:contact, :with_conversation, team: @team, phone: "+33639980003")
    blocked.block!(by: @admin)
    other = create(:contact, :with_conversation, phone: "+33639980003")

    _, service = receive(from: "+33639980003")

    assert_equal other, service.message.sender
  end

  test "refuses an SMS without text" do
    assert_equal :invalid, receive(from: "+33639980002", text: " ").first
  end
end
