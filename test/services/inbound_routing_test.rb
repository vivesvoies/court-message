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

  # The "Free Mobile" risk: a lookup by a nil number finds any contact saved
  # without one.
  test "never looks a contact up when the sender has no number once normalized" do
    nobody = create(:contact, team: @sending_team)
    nobody.update_columns(phone: nil)

    routing = InboundRouting.new(from: "+33639980001", phone_line: @line)

    routing.stub(:sender, nil) do
      route = routing.route

      assert_equal :not_a_person, route.outcome
      assert_nil route.contact
    end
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
