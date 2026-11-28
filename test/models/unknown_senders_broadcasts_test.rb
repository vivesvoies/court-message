require "test_helper"

# What the three conversation lists, and the count on the third tab, receive
# as an unknown number writes in, gets named, or gets blocked. The lists are
# exclusive: a conversation is in "Toutes" (and its agents' "Mes"), or in
# "Expéditeurs inconnus", or nowhere once blocked.
class UnknownSendersBroadcastsTest < ActiveSupport::TestCase
  include Turbo::Broadcastable::TestHelper

  setup do
    @team = create(:team)
    @line = create(:gateway_phone_line, inbound_team: @team)
    @agent = create(:user, teams: [ @team ])
  end

  test "an SMS from an unknown number lands in the unknown senders' list only, and counts" do
    received = list_broadcasts { receive_sms("+33639980002") }

    assert_equal [ "remove", "prepend" ], actions(received[:unknown])
    assert_includes received[:unknown].last.to_html, "Expéditeur inconnu"
    assert_empty received[:team], "not in Toutes les conversations"
    assert_equal "1", count_shown(received[:count])
  end

  test "naming the contact moves its conversation to the team's list" do
    contact = receive_sms("+33639980002").sender

    received = list_broadcasts { contact.update!(name: "Mme Martin") }

    assert_equal [ "remove" ], actions(received[:unknown])
    assert_moved_in(received[:team])
    assert_not_includes received[:team][1].to_html, "Expéditeur inconnu"
    assert_nil count_shown(received[:count]), "no count left: the badge hides"
  end

  test "blocking an unknown number takes its conversation off every list" do
    contact = receive_sms("+33639980002").sender

    received = list_broadcasts { contact.block!(by: @agent) }

    assert_equal [ "remove" ], actions(received[:unknown])
    assert_equal [ "remove" ], actions(received[:team])
    assert_nil count_shown(received[:count])
  end

  test "blocking a known contact takes its conversation off the team's and its agents' lists" do
    contact = create(:contact, team: @team)
    conversation = create(:conversation, contact:)
    conversation.agents << @agent

    received = list_broadcasts { contact.block!(by: @agent) }

    assert_equal [ "remove" ], actions(received[:team])
    assert_equal [ "remove" ], actions(received[:agent])
    assert_equal [ "remove" ], actions(received[:unknown])
  end

  test "unblocking puts it back where it belongs" do
    contact = receive_sms("+33639980002").sender
    contact.block!(by: @agent)

    received = list_broadcasts { contact.unblock! }

    assert_moved_in(received[:unknown])
    assert_equal "1", count_shown(received[:count])
  end

  test "later SMS from an unknown number keep it in the unknown senders' list" do
    receive_sms("+33639980002")

    received = list_broadcasts { receive_sms("+33639980002", "Encore moi") }

    assert_equal [ "remove", "prepend" ], actions(received[:unknown])
    assert_empty received[:team]
  end

  test "a known contact's very first SMS brings its new conversation to the team's list" do
    contact = create(:contact, team: @team, name: "Mme Martin")

    received = list_broadcasts { receive_sms(contact.phone) }

    assert_equal [ "remove", "prepend" ], actions(received[:team])
    assert_empty received[:unknown]
  end

  private

  def receive_sms(from, text = "Bonjour")
    service = InboundMessagesService.new({ from:, text: }, phone_line: @line)
    service.call
    service.message
  end

  def list_broadcasts
    streams = {
      team: "team_conversations_list_#{@team.id}",
      agent: "user_conversations_list_#{@agent.id}",
      unknown: Conversation.unknown_senders_stream(@team),
      count: Team.unknown_senders_count_stream(@team)
    }
    seen = streams.transform_values { |stream| broadcasts(stream).size }
    yield
    streams.to_h { |key, stream| [ key, broadcasts(stream).drop(seen[key]).flat_map { |payload| parse(payload) } ] }
  end

  def parse(payload)
    Nokogiri::HTML5.parse(ActiveSupport::JSON.decode(payload)).at("body").element_children
  end

  def actions(elements) = elements.map { |element| element["action"] }

  # Removed, then prepended, on the same stream; a refresh in place may follow
  # (the contact's change touches its conversation), never another remove.
  def assert_moved_in(elements)
    assert_equal [ "remove", "prepend" ], actions(elements).first(2)
    assert_empty actions(elements).drop(2) - [ "replace" ]
  end

  # The number the badge shows after the last broadcast, nil when hidden.
  def count_shown(elements)
    badge = elements.last&.at("template span")
    return nil if badge.nil? || badge.has_attribute?("hidden")

    badge.text.strip
  end
end
