require "application_system_test_case"
require_relative "../support/turbo_race_harness"

# The three conversation lists, each open in its own browser, while SMS from
# unknown numbers come in, get named, get blocked. Every change must reach
# each list live, in the right list only, and the count on the third tab must
# follow everywhere.
class UnknownSendersTest < ApplicationSystemTestCase
  include TurboRaceHarness
  include ActionView::RecordIdentifier

  UNKNOWN = "+33639980002".freeze
  UNKNOWN_SHOWN = "06 39 98 00 02".freeze

  setup do
    @team = create(:team)
    @line = create(:gateway_phone_line, inbound_team: @team)
    @agent = create(:user, teams: [ @team ])
    @colleague = create(:user, teams: [ @team ])
    @receptionist = create(:user, teams: [ @team ])

    @mine = create(:contact, :with_conversation, team: @team, name: "Mme Martin")
    @mine.conversation.agents << @agent
    create(:inbound_message, sender: @mine, conversation: @mine.conversation)
  end

  teardown do
    @open_lists&.each { |list| using_session(list) { wait_for_requests } }
  end

  test "an unknown sender reaches the third tab only, then moves to the team's list once named" do
    open_list(:mine, @agent)
    open_list(:all, @colleague)
    open_list(:unknown, @receptionist)
    each_list { assert_unknown_count(0) }
    using_session(:all) { assert_no_selector "[role=tab][title='Expéditeurs inconnus']" }

    receive_sms(UNKNOWN)

    each_list { assert_unknown_count(1) }
    using_session(:all) { assert_selector "[role=tab][title='Expéditeurs inconnus']" }
    using_session(:unknown) { assert_selector "#conversations li.Conversation:first-child", text: UNKNOWN_SHOWN }
    using_session(:all) { assert_listed [ "Mme Martin" ] }
    using_session(:mine) { assert_listed [ "Mme Martin" ] }

    using_session(:unknown) do
      open_conversation(UNKNOWN_SHOWN)
      assert_selector ".ConversationDetail__footer .ConversationDetail__unknown-actions", text: "associé à personne dans le répertoire"
      click_on "Créer le contact"
      assert_selector ".ContactEdit__unknown-hint"
      assert_selector "input#contact_name:focus"
      fill_in "contact_name", with: "M. Durand"
      click_on "Enregistrer les modifications"
      assert_text "M. Durand"
    end

    each_list { assert_unknown_count(0) }
    using_session(:all) do
      assert_selector "#conversations li.Conversation:first-child", text: "M. Durand"
      assert_listed [ "M. Durand", "Mme Martin" ]
    end
    using_session(:mine) { assert_listed [ "Mme Martin" ] }
    using_session(:all) { assert_no_selector "[role=tab][title='Expéditeurs inconnus']" }
    using_session(:unknown) do
      visit team_conversations_url(@team, show: "unknown")
      assert_selector "[role=tab][aria-selected=true][title='Expéditeurs inconnus']", text: "Expéditeurs inconnus"
    end
  end

  test "a blocked number leaves every list, and its later SMS are ignored" do
    open_list(:all, @colleague)
    open_list(:unknown, @receptionist)
    receive_sms(UNKNOWN)
    using_session(:unknown) do
      assert_unknown_count(1)
      open_conversation(UNKNOWN_SHOWN)
      click_on "Ignorer ce numéro"
      within("dialog#confirm") do
        assert_text "Ses prochains SMS n’arriveront plus"
        click_on "Ignorer"
      end
      assert_text "Numéro ignoré"
      assert_no_selector "#conversations li.Conversation"
      wait_for_stream_subscriptions
    end
    using_session(:all) { assert_unknown_count(0) }

    assert_no_difference("Message.count") { receive_sms(UNKNOWN, "Encore moi") }

    sleep 0.5 # what a broadcast would need to arrive
    using_session(:unknown) do
      assert_unknown_count(0)
      assert_no_selector "#conversations li.Conversation"
    end
    using_session(:all) { assert_listed [ "Mme Martin" ] }
  end

  test "fifty unknown senders: the count reads 50 and the list pages" do
    50.times { |i| receive_sms(format("+336399801%02d", i)) }
    open_list(:unknown, @receptionist)

    using_session(:unknown) do
      assert_unknown_count(50)
      receive_sms("+33639980199")
      assert_unknown_count(51)
      assert_selector "#conversations li.Conversation:first-child", text: "06 39 98 01 99"
    end
  end

  private

  def open_list(list, user)
    (@open_lists ||= []) << list
    using_session(list) do
      sign_in user
      resize_screen
      visit team_conversations_url(@team, show: list)
      assert_selector "[role=tab][aria-selected=true]"
      install_race_harness
      wait_for_stream_subscriptions
    end
  end

  def resize_screen = resize_to_desktop

  def each_list(&block)
    @open_lists.each { |list| using_session(list, &block) }
  end

  # Waits for the conversation's frame to finish loading. Turbo shows its
  # content first, then, on the next repaint, promotes the frame to a visit
  # ("advance"), which cancels any visit a click started meanwhile. Headless
  # Chrome throttles repaints in windows without focus, and this test has
  # three of them.
  def open_conversation(shown)
    page.execute_script(<<~JS)
      const frame = document.getElementById("primary")
      frame.removeAttribute("data-test-loaded")
      frame.addEventListener("turbo:frame-load", () => frame.setAttribute("data-test-loaded", ""), { once: true })
    JS
    find("#conversations li.Conversation", text: shown).find(".Conversation__link").click
    assert_selector "turbo-frame#primary[data-test-loaded]"
    # On a phone the open conversation covers the list.
    assert_selector "#conversations li.Conversation--active", text: shown, visible: :all
    assert_selector "#conversation_detail .ConversationDetail__title", text: shown
    wait_for_requests
    wait_for_stream_subscriptions
  end

  # Same path as an SMS arriving through the gateway.
  def receive_sms(from, text = "Bonjour, c’est pour un rendez-vous")
    InboundMessagesService.new({ from:, text: }, phone_line: @line).call
  end

  def assert_unknown_count(count)
    if count.zero?
      assert_selector "#unknown_senders_count_#{@team.id}[hidden]", visible: :all
    else
      assert_selector "#unknown_senders_count_#{@team.id}[aria-label^='#{count} ']", text: count > 9 ? "9+" : count.to_s
    end
  end

  def assert_listed(names)
    assert_selector "#conversations li.Conversation", count: names.size
    assert_equal names, all("#conversations li.Conversation .Conversation__contact").map { |name| name.text.strip }
  end
end

# The same, on a phone: lists and conversation share one column there.
class UnknownSendersOnMobileTest < UnknownSendersTest
  private

  def resize_screen = resize_to_mobile
end
