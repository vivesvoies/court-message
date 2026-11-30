require "test_helper"
require_relative "../support/whatsapp_media"

# Files are served by MediaController alone: to agents who may read the
# conversation, logged, never cached, never run in our origin.
class MediaControllerTest < ActionDispatch::IntegrationTest
  include WhatsappMedia::TestHelpers

  setup do
    @message = received_media
    WhatsappMediaFetch.new(@message, client: FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread)).call
    @team = @message.conversation.team
    @user = create(:user, teams: [ @team ])
  end

  def capture_log
    io = StringIO.new
    # At production's level: a line logged below it would be lost there.
    logger = ActiveSupport::Logger.new(io, level: :info)
    Rails.logger.broadcast_to(logger)
    yield
    io.string
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  test "serves the photo inline to an agent of the team, logged, not cached, sandboxed" do
    sign_in(@user)

    log = capture_log { get message_media_url(@message) }

    assert_response :success
    assert_equal media_fixture("photo.jpg").binread, response.body
    assert_equal "image/jpeg", response.media_type
    assert_match(/\Ainline/, response.headers["Content-Disposition"])
    assert_equal %w[no-store private], response.headers["Cache-Control"].split(", ").sort
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "sandbox; default-src 'none'", response.headers["Content-Security-Policy"]
    assert_includes log, "Media opened: user #{@user.id} message #{@message.id} conversation #{@message.conversation_id}"
  end

  test "a PDF only downloads" do
    pdf = received_media(:message_document)
    WhatsappMediaFetch.new(pdf, client: FakeMediaClient.new(bytes: media_fixture("attestation.pdf").binread)).call
    sign_in(@user)

    get message_media_url(pdf)

    assert_response :success
    assert_match(/\Aattachment; filename="avis-imposition.pdf"/, response.headers["Content-Disposition"])
  end

  test "serves a range, for audio players, logging only the first" do
    sign_in(@user)

    log = capture_log { get message_media_url(@message), headers: { "Range" => "bytes=2-5" } }

    assert_response :partial_content
    assert_equal media_fixture("photo.jpg").binread[2..5], response.body
    assert_equal "bytes 2-5/#{media_fixture('photo.jpg').size}", response.headers["Content-Range"]
    assert_not_includes log, "Media opened"
  end

  test "an agent of another team gets nothing" do
    sign_in(create(:user, teams: [ create(:team) ]))

    log = capture_log { get message_media_url(@message) }

    assert_response :forbidden
    assert_not_includes response.body, "JFIF"
    assert_not_includes log, "Media opened"
  end

  test "nobody signed in gets nothing" do
    get message_media_url(@message)

    assert_redirected_to new_user_session_url
  end

  test "a file not fetched, refused or deleted is not found" do
    pending = received_media
    sign_in(@user)

    assert_raises(ActiveRecord::RecordNotFound) { get message_media_url(pending) }
  end

  test "the thread shows the photo, plays the voice note on demand, and links the PDF, all through this controller" do
    voice = received_media(:message_audio)
    WhatsappMediaFetch.new(voice, client: FakeMediaClient.new(bytes: media_fixture("voice.ogg").binread)).call
    pdf = received_media(:message_document)
    WhatsappMediaFetch.new(pdf, client: FakeMediaClient.new(bytes: media_fixture("attestation.pdf").binread)).call
    waiting = received_media
    sign_in(@user)

    get team_conversation_url(@team, @message.conversation)

    assert_response :success
    assert_select "##{ActionView::RecordIdentifier.dom_id(@message)} img.Message__photo[src=?]", message_media_path(@message)
    assert_select "##{ActionView::RecordIdentifier.dom_id(@message)} .Message__caption", "Mon attestation"
    assert_select "##{ActionView::RecordIdentifier.dom_id(voice)} audio[controls][preload=none][src=?]", message_media_path(voice)
    assert_select "##{ActionView::RecordIdentifier.dom_id(pdf)} a.Message__document[download][href=?]", message_media_path(pdf)
    assert_select "##{ActionView::RecordIdentifier.dom_id(waiting)} .Message__content", /Photo en cours de réception…/
    assert_no_match %r{/rails/active_storage}, response.body
  end

  test "a file gone from storage (a disk emptied by a deploy) is not found, not an error" do
    sign_in(@user)
    blob = @message.media.blob
    blob.service.delete(blob.key)

    get message_media_url(@message)

    assert_response :not_found
  end

  test "the thread loads files without a query per file" do
    others = Array.new(2) { received_media }
    sign_in(@user)
    get team_conversation_url(@team, @message.conversation)
    waiting = count_queries { get team_conversation_url(@team, @message.conversation) }

    others.each { |other| WhatsappMediaFetch.new(other, client: FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread)).call }
    fetched = count_queries { get team_conversation_url(@team, @message.conversation) }

    assert_equal waiting, fetched, "two more photos cost no query"
  end

  test "Active Storage's own routes are off" do
    assert_not Rails.application.routes.named_routes.key?(:rails_service_blob)
    assert_not Rails.application.routes.named_routes.key?(:rails_blob_representation)
  end
end
