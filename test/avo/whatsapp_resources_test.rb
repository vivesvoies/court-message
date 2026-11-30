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
end
