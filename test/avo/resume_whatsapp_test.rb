require "test_helper"

class ResumeWhatsappTest < ActiveSupport::TestCase
  test "resumes WhatsApp on a line Meta's refusal switched off" do
    line = create(:phone_line, whatsapp_phone_number_id: "1065")
    line.pause_whatsapp!("Meta error 190")

    action = Avo::Actions::ResumeWhatsapp.new
    action.handle(query: [ line.reload ], fields: {}, current_user: nil, resource: nil)

    assert line.reload.whatsapp_usable?
    assert_nil line.whatsapp_paused_reason
  end
end
