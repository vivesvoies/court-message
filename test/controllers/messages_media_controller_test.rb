require "test_helper"
require_relative "../support/whatsapp_media"

# An agent joins a photo or a PDF: on WhatsApp while the person's window is
# open, never by SMS.
class MessagesMediaControllerTest < ActionDispatch::IntegrationTest
  include WhatsappMedia::TestHelpers

  setup do
    @conversation = whatsapp_conversation
    @user = create(:user, teams: [ @conversation.team ])
    sign_in(@user)
  end

  def file(name, type = "application/octet-stream") = Rack::Test::UploadedFile.new(media_fixture(name), type)

  def send_file(upload, content: "", client: FakeClient.new, client_token: nil, **params)
    @client = client
    WhatsappClient.stub(:new, client) do
      post messages_url, params: { message: { conversation_id: @conversation.id, content:, media: upload, client_token: }.compact, **params },
        as: :turbo_stream
    end
    Message.where(conversation: @conversation).order(:id).last
  end

  test "sends a photo on WhatsApp in the window, the agent's words as its caption" do
    message = send_file(file("photo.jpg"), content: "Le plan d’accès")

    assert_response :success
    assert message.whatsapp_channel?
    assert message.media_attached?
    assert_equal "image/jpeg", message.media.blob.content_type
    assert_equal "Le plan d’accès", message.content
    upload = @client.uploads.sole
    assert_equal [ @line.whatsapp_phone_number_id, "image/jpeg", media_fixture("photo.jpg").binread ],
      upload.values_at(:phone_number_id, :content_type, :bytes)
    payload = @client.calls.sole[:payload]
    assert_equal "image", payload[:type]
    assert_equal({ id: "media.uploaded", caption: "Le plan d’accès" }, payload[:image])
    assert_equal "media", message.attempts.sole.kind
    assert message.submitted_status?
  end

  test "sends a PDF as a document under its name, with no words needed" do
    message = send_file(file("attestation.pdf"))

    assert_equal "Document : attestation.pdf", message.content
    assert_equal({ id: "media.uploaded", filename: "attestation.pdf" }, @client.calls.sole[:payload][:document])
  end

  test "refuses a file whose bytes are not a photo or a PDF, whatever its name" do
    assert_no_difference("Message.count") { send_file(file("page.jpg", "image/jpeg"), content: "Voici") }

    assert_response :unprocessable_entity
    assert_match "Fichier non accepté", flash[:notice]
    assert_empty @client.uploads
  end

  test "refuses a photo over Meta's 5 MB" do
    big = Tempfile.new([ "big", ".jpg" ])
    big.binmode
    big.write(media_fixture("photo.jpg").binread + ("\x00" * 5.megabytes).b)
    big.flush

    assert_no_difference("Message.count") { send_file(Rack::Test::UploadedFile.new(big.path, "image/jpeg")) }

    assert_match "Fichier trop lourd", flash[:notice]
  ensure
    big&.close!
  end

  test "outside the window a file goes nowhere, not even by SMS when asked" do
    @recipient.update!(last_inbound_at: 2.days.ago)

    assert_no_difference("Message.count") { send_file(file("photo.jpg"), content: "Voici") }
    assert_response :unprocessable_entity
    assert_match "les photos et PDF ne partent que sur WhatsApp", flash[:notice]

    assert_no_difference("Message.count") { send_file(file("photo.jpg"), content: "Voici", sms_anyway: "1") }
    assert_empty @client.calls
  end

  test "a file WhatsApp can't carry ends « Message non distribué » with « Réessayer », never by SMS" do
    message = send_file(file("photo.jpg"), client: FakeClient.new(meta_refuses(131026)))

    message.reload
    assert message.whatsapp_channel?
    assert message.failed_status?
    assert message.retryable?
    assert_equal "media", message.provider_info.dig("whatsapp_fallback", "no_sms")
    assert_nil message.outbound_uuid, "nothing handed to the SMS gateway"
  end

  test "an upload Meta refuses sends nothing, and ends « Message non distribué »" do
    client = FakeClient.new
    client.upload_answer = WhatsappClient::Answer.new(outcome: :not_sent, error_title: "media upload: Net::ReadTimeout")

    message = send_file(file("photo.jpg"), client:)

    assert_empty client.calls
    assert message.reload.failed_status?
    assert message.whatsapp_channel?
  end

  test "« Réessayer » sends the file again in the window, and refuses it once the window has closed" do
    message = send_file(file("photo.jpg"), client: FakeClient.new(meta_refuses(131000)))
    assert message.reload.failed_status?

    @recipient.update!(last_inbound_at: 2.days.ago)
    WhatsappClient.stub(:new, FakeClient.new) { post retry_message_url(message), as: :turbo_stream }
    assert_response :unprocessable_entity
    assert_match "les photos et PDF ne partent que sur WhatsApp", response.body
    assert message.reload.failed_status?
    assert message.whatsapp_channel?

    @recipient.update!(last_inbound_at: 1.hour.ago)
    client = FakeClient.new
    WhatsappClient.stub(:new, client) { post retry_message_url(message), as: :turbo_stream }
    assert_response :success
    assert_equal 1, client.uploads.size
    assert message.reload.submitted_status?
  end

  test "« Envoyer par SMS » is refused for a file" do
    message = send_file(file("photo.jpg"), client: FakeClient.new(meta_refuses(131000)))

    post send_by_sms_message_url(message), as: :turbo_stream

    assert_response :unprocessable_entity
    assert message.reload.whatsapp_channel?
    assert_nil message.provider_info["whatsapp_fallback"], "never handed to the fallback"
  end

  test "the composer offers a file in the window, and explains why not outside it" do
    get new_message_url(conversation_id: @conversation.id)
    assert_select "label.MessageForm__attach-btn:not([hidden])"
    assert_select "button.MessageForm__attach-btn[disabled][hidden]"

    @recipient.update!(last_inbound_at: 2.days.ago)
    get new_message_url(conversation_id: @conversation.id)
    assert_select "label.MessageForm__attach-btn[hidden]"
    assert_select "button.MessageForm__attach-btn[disabled]:not([hidden])[title*=?]", "seulement sur WhatsApp"
  end

  test "a form sent again with the same file sends it once" do
    token = SecureRandom.uuid
    first = send_file(file("photo.jpg"), client_token: token)
    assert_no_difference("Message.count") { send_file(file("photo.jpg"), client_token: token) }

    assert_response :success
    assert_empty @client.uploads, "the second request sent nothing"
    assert first.reload.submitted_status?

    assert_difference("Message.count") { send_file(file("photo.jpg"), client_token: SecureRandom.uuid) }
  end

  test "caps the words sent with a file at Meta's 1,024 characters" do
    assert_no_difference("Message.count") { send_file(file("photo.jpg"), content: "a" * 1025) }

    assert_match "Texte trop long", flash[:notice]
  end
end
