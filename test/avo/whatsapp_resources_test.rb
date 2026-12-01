require "test_helper"

class WhatsappResourcesTest < ActionDispatch::IntegrationTest
  setup do
    sign_in create(:user, role: :super_admin)
    @event = create(:whatsapp_event, error: "item 0 (message): WhatsappWebhook::UnknownLine")
    @recipient = create(:whatsapp_recipient, profile_name: "Samira H.")
  end

  test "shows WhatsApp events and people" do
    get "/avo/resources/whatsapp_events"
    assert_response :success
    get "/avo/resources/whatsapp_events/#{@event.id}"
    assert_response :success
    assert_includes response.body, "UnknownLine"
    get "/avo/resources/whatsapp_recipients/#{@recipient.id}"
    assert_response :success
    assert_includes response.body, "Samira H."
  end

  test "never changes or deletes them" do
    delete "/avo/resources/whatsapp_events/#{@event.id}"
    assert_response :forbidden
    patch "/avo/resources/whatsapp_recipients/#{@recipient.id}", params: { record: { profile_name: "X" } }
    assert_response :forbidden
    contact = create(:contact)
    # Avo fails on an association the resource doesn't show: either way, no link.
    begin
      post "/avo/resources/whatsapp_recipients/#{@recipient.id}/contacts", params: { fields: { related_id: contact.id } }
    rescue NoMethodError
      nil
    end
    assert_nil contact.reload.whatsapp_recipient_id
    assert WhatsappEvent.exists?(@event.id)
    assert_equal "Samira H.", @recipient.reload.profile_name
  end

  test "edits a phone line's WhatsApp ids" do
    line = create(:phone_line)

    get "/avo/resources/phone_lines/#{line.id}/edit"
    assert_response :success
    assert_includes response.body, "WhatsApp : identifiant du numéro"
  end

  test "shows when and why WhatsApp stopped on a line" do
    line = create(:phone_line, whatsapp_phone_number_id: "1065")
    line.pause_whatsapp!("Meta error 190")

    get "/avo/resources/phone_lines/#{line.id}"

    assert_response :success
    assert_includes response.body, "Meta error 190"
  end

  test "shows Meta's templates and a team's modèles, and installs the reminders on a team" do
    template = create(:whatsapp_template, name: "rappel_rdv", template_key: "rappel_rdv")
    team = create(:team, places: [ "par téléphone" ])

    get "/avo/resources/whatsapp_templates/#{template.id}"
    assert_response :success
    assert_includes response.body, "rappel_rdv"

    Avo::Actions::InstallReminders.new.handle(query: [ team ], fields: {}, current_user: nil, resource: nil)
    assert_equal [ "Rappel de rendez-vous", "Rappel d’atelier", "Invitation à un atelier" ], team.team_templates.reload.map(&:title)

    get "/avo/resources/team_templates/#{team.team_templates.first.id}"
    assert_response :success
    assert_includes response.body, "Je confirme"
    get "/avo/resources/teams/#{team.slug}"
    assert_response :success
    assert_includes response.body, "par téléphone"
  end
end
