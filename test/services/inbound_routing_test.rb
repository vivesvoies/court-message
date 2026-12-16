require "test_helper"

class InboundRoutingTest < ActiveSupport::TestCase
  setup do
    @line = create(:gateway_phone_line)
    @sending_team = create(:team, phone_line: @line)
    @reception_team = create(:team)
    @line.update!(inbound_team: @reception_team)
  end

  def route(from) = InboundRouting.new(from:, phone_line: @line).route

  test "prefers the contact of the team that sends through the line" do
    create(:contact, team: @reception_team, phone: "+33639980001", created_at: 2.days.ago)
    mine = create(:contact, team: @sending_team, phone: "+33639980001")

    assert_equal mine, route("+33639980001").contact
  end

  test "then the reception team's, then the oldest" do
    create(:contact, team: create(:team), phone: "+33639980001", created_at: 3.days.ago)
    received = create(:contact, team: @reception_team, phone: "+33639980001")
    assert_equal received, route("+33639980001").contact

    received.destroy!
    assert_equal 3.days.ago.to_date, route("+33639980001").contact.created_at.to_date
  end

  test "leaves archived teams out" do
    archived = create(:team)
    create(:contact, team: archived, phone: "+33639980001")
    archived.archive!

    assert_equal :new_contact, route("+33639980001").outcome
  end

  test "routes a named sender to the contact a super admin gave that name" do
    immersion = create(:contact, :named_sender, team: @reception_team)

    assert_equal :contact, route("ImmerFacile").outcome
    assert_equal immersion, route("immerfacile").contact
    assert_equal :not_a_person, route("Free Mobile").outcome
  end

  test "picks a named sender's team the way it picks a number's" do
    create(:contact, :named_sender, team: @reception_team)
    mine = create(:contact, :named_sender, team: @sending_team)
    archived = create(:team)
    create(:contact, :named_sender, team: archived, created_at: 2.days.ago)
    archived.archive!

    assert_equal mine, route("ImmerFacile").contact
  end

  test "a named sender is not a known number" do
    create(:contact, :named_sender, team: @reception_team, sender_name: "2050")

    assert_equal :contact, route("2050").outcome
    assert_equal :new_contact, route("+33639980001").outcome
  end

  test "tells people from senders that are not" do
    assert InboundRouting.new(from: "+33639980001").person?
    assert InboundRouting.new(from: "0639980001").person?
    assert_not InboundRouting.new(from: "2050").person?
    assert_not InboundRouting.new(from: "36179").person?
    assert_not InboundRouting.new(from: "Free Mobile").person?
    assert_not InboundRouting.new(from: "").person?
  end

  test "finds a Vonage line by the number the SMS was sent to" do
    vonage = create(:phone_line, inbound_team: @reception_team)

    assert_equal vonage, InboundRouting.new(from: "+33639980001", to: vonage.phone.delete_prefix("+")).phone_line
  end
end
