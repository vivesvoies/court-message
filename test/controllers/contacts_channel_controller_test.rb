require "test_helper"
require_relative "../support/whatsapp_sends"

# « Canal privilégié » on the contact's page, « Canal par défaut » on the
# team's, and what the conversation's header says about reaching the person.
class ContactsChannelControllerTest < ActionDispatch::IntegrationTest
  include WhatsappSends

  setup do
    @conversation = whatsapp_conversation
    @team = @conversation.team
    @user = create(:user, teams: [ @team ])
    sign_in(@user)
  end

  def choose(channel, contact: @contact, as: :turbo_stream)
    patch channel_team_contact_url(@team, contact), params: { preferred_channel: channel }, as:
  end

  test "the contact's page offers the three choices, the current one pressed, and the hint" do
    @team.update!(default_channel: "whatsapp")

    get team_contact_url(@team, @contact)

    assert_select ".ChannelChoice .cm-label", text: "Canal privilégié"
    assert_select ".ChannelChoice__option", count: 3
    assert_select ".ChannelChoice__option[aria-pressed=true]", text: "Par défaut (WhatsApp)"
    assert_select ".ChannelChoice__hint", text: "Choisissez WhatsApp avec l’accord de la personne."
  end

  test "one click saves the choice and answers with the control, saying it is saved" do
    choose("whatsapp")

    assert_response :success
    assert_equal "whatsapp", @contact.reload.preferred_channel
    assert_select "turbo-stream[action=replace][target=?]", "channel_contact_#{@contact.id}"
    assert_select ".ChannelChoice__option[aria-pressed=true]", text: "WhatsApp"
    assert_select ".ChannelChoice__saved", text: "Enregistré"

    choose("")
    assert_nil @contact.reload.preferred_channel, "back to the team's default"
  end

  test "without JavaScript, a click comes back to the contact's page" do
    choose("sms", as: nil)

    assert_redirected_to team_contact_url(@team, @contact)
    assert_equal "sms", @contact.reload.preferred_channel
  end

  test "an unknown channel changes nothing" do
    choose("pigeon")

    assert_response :unprocessable_content
    assert_nil @contact.reload.preferred_channel
  end

  test "a contact whose old number the form would refuse still takes the choice" do
    @contact.update_columns(phone: "+3312")

    choose("sms")

    assert_equal "sms", @contact.reload.preferred_channel
  end

  test "someone not yet named has no choice to make" do
    unknown = create(:contact, team: @team, name: nil, origin: :inbound, phone: "+33639980042")

    choose("whatsapp", contact: unknown)

    assert_response :unprocessable_content
    assert_nil unknown.reload.preferred_channel
  end

  test "another team's contact can't be changed" do
    stranger = create(:contact, team: create(:team, phone_line: @line), phone: "+33639980042")

    patch channel_team_contact_url(stranger.team, stranger), params: { preferred_channel: "sms" }, as: :turbo_stream

    assert_response :forbidden
    assert_nil stranger.reload.preferred_channel
  end

  test "no choice where the line has no WhatsApp" do
    @line.update!(whatsapp_phone_number_id: nil)
    get team_contact_url(@team, @contact)
    assert_select ".ChannelChoice", count: 0
  end

  test "the conversation's header says the channel and what is known about reaching the person" do
    @contact.update!(sms_refused_at: Time.current, preferred_channel: "whatsapp")
    @recipient.update!(unreachable_at: Time.current)

    get team_conversation_url(@team, @conversation)

    assert_select ".ConversationDetail__notes",
      text: "Canal privilégié : WhatsApp · Pas de WhatsApp sur ce numéro pour l’instant · Nos SMS n’arrivent pas chez cette personne"
  end

  test "the header gives the team's default when the person has none, and nothing about WhatsApp where the line has none" do
    get team_conversation_url(@team, @conversation)
    assert_select ".ConversationDetail__notes", text: "Canal privilégié : SMS (par défaut)"

    @line.update!(whatsapp_phone_number_id: nil)
    get team_conversation_url(@team, @conversation)
    assert_select ".ConversationDetail__notes", count: 0
  end

  test "a team admin sets the team's « Canal par défaut »; a member can't" do
    get edit_team_url(@team)
    assert_response :forbidden, "members don't edit the team"

    admin = create(:user, teams: [ @team ], role: :team_admin)
    sign_in(admin)
    get edit_team_url(@team)
    assert_select "input[type=radio][name='team[default_channel]']", count: 2

    patch team_url(@team), params: { team: { default_channel: "whatsapp" } }
    assert_equal "whatsapp", @team.reload.default_channel

    patch team_url(@team), params: { team: { default_channel: "pigeon" } }
    assert_response :unprocessable_content
    assert_equal "whatsapp", @team.reload.default_channel

    sign_in(@user)
    patch team_url(@team), params: { team: { default_channel: "sms" } }
    assert_response :forbidden
    assert_equal "whatsapp", @team.reload.default_channel
  end
end
