require "test_helper"
require_relative "../support/whatsapp_media"

# A file a person sent on WhatsApp, fetched from Meta and attached to its
# message, once, whatever Meta answers.
class WhatsappMediaFetchTest < ActiveSupport::TestCase
  include WhatsappMedia::TestHelpers
  include ActiveJob::TestHelper

  def fetch(message, client)
    WhatsappMediaFetch.new(message, client:).call
  end

  test "a received photo waits for its file, and its job is asked once the message is saved" do
    message = nil
    assert_enqueued_jobs(1, only: WhatsappMediaFetchJob) { message = received_media }

    assert message.media_pending?
    assert_equal "1003383421387256", message.media_info["id"]
    assert_equal "Mon attestation", message.media_info["caption"]
    assert_enqueued_with(job: WhatsappMediaFetchJob, args: [ message.id ])
  end

  test "attaches the photo, read from its bytes, and says what came" do
    message = received_media
    client = FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread)

    assert_equal :attached, fetch(message, client)

    message.reload
    assert message.media_attached?
    assert_equal "image/jpeg", message.media.blob.content_type
    assert_equal "photo-#{message.id}.jpg", message.media.blob.filename.to_s, "a neutral name"
    assert_equal "Photo Légende : « Mon attestation »", message.content
    assert_equal [ "1003383421387256" ], client.lookups
  end

  test "keeps a voice note and a PDF, the PDF under its name" do
    voice = received_media(:message_audio)
    pdf = received_media(:message_document)

    assert_equal :attached, fetch(voice, FakeMediaClient.new(bytes: media_fixture("voice.ogg").binread))
    assert_equal :attached, fetch(pdf, FakeMediaClient.new(bytes: media_fixture("attestation.pdf").binread))

    assert_equal [ "audio/ogg", "Message vocal" ], [ voice.reload.media.blob.content_type, voice.content ]
    assert_equal [ "application/pdf", "avis-imposition.pdf", "Document : avis-imposition.pdf" ],
      [ pdf.reload.media.blob.content_type, pdf.media.blob.filename.to_s, pdf.content ]
  end

  test "refuses a file whose bytes are not a photo, a voice note or a PDF, whatever it claims" do
    message = received_media
    client = FakeMediaClient.new(bytes: media_fixture("page.jpg").binread)

    assert_equal :refused, fetch(message, client)

    message.reload
    assert message.media_refused?
    assert_not message.media.attached?
    assert_equal "Fichier non accepté : demandez un PDF ou une photo. Légende : « Mon attestation »", message.content
    assert_equal 0, ActiveStorage::Blob.count, "nothing kept"
  end

  test "refuses a file over 20 MB, by Meta's size, without downloading it" do
    message = received_media
    client = FakeMediaClient.new(bytes: "x", file_size: 21.megabytes)

    assert_equal :refused, fetch(message, client)

    assert_empty client.downloads
    assert_match "Fichier trop lourd (plus de 20 Mo)", message.reload.content
  end

  test "refuses a file that turns out over 20 MB while it downloads" do
    message = received_media
    client = FakeMediaClient.new(bytes: :too_big, file_size: 1000)

    assert_equal :refused, fetch(message, client)
    assert_equal "too_big", message.reload.media_info["reason"]
  end

  test "gives up for good on a file Meta no longer knows" do
    message = received_media

    assert_equal :failed, fetch(message, FakeMediaClient.new(info: :gone))

    assert message.reload.media_failed?
    assert_match "Photo non récupérée : demandez à la personne de l’envoyer de nouveau.", message.content
  end

  test "stays pending when Meta fails, keeping the error and counting the tries" do
    message = received_media

    assert_equal :retry, fetch(message, FakeMediaClient.new(info: :error))
    assert_equal :retry, fetch(message, FakeMediaClient.new(bytes: "HTTP 404"))

    message.reload
    assert message.media_pending?
    assert_equal [ 2, "HTTP 404" ], message.media_info.values_at("tries", "error")
    assert_equal "Photo en cours de réception… Légende : « Mon attestation »", message.content
  end

  test "stays pending when the bytes don't match Meta's hash" do
    message = received_media
    client = FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread, sha256: "0" * 64)

    assert_equal :retry, fetch(message, client)
    assert message.reload.media_pending?
  end

  test "a file already fetched is not fetched again" do
    message = received_media
    fetch(message, FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread))
    client = FakeMediaClient.new(bytes: media_fixture("scan.png").binread)

    assert_equal :skipped, fetch(message.reload, client)
    assert_empty client.lookups
  end

  test "two fetches at once attach one file, and drop the other copy" do
    message = received_media
    stale = Message.find(message.id)
    fetch(message, FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread))

    # The second read the row before the first attached: it finds out under the lock.
    stale.media_status = "pending"
    stale.clear_changes_information
    assert_equal :skipped, fetch(stale, FakeMediaClient.new(bytes: media_fixture("scan.png").binread))

    assert_equal "image/jpeg", message.reload.media.blob.content_type
    assert_equal 1, ActiveStorage::Blob.count
  end

  test "after 7 days, Meta's id is dead: given up without asking" do
    message = received_media
    client = FakeMediaClient.new

    assert_equal :failed, WhatsappMediaFetch.new(message, client:).call(now: 7.days.from_now)
    assert_empty client.lookups
  end

  test "the sweep fetches what is pending past 5 minutes, and only that" do
    old = received_media
    old.update_columns(created_at: 6.minutes.ago)
    fresh = received_media
    done = received_media
    done.update_columns(media_status: "attached", created_at: 1.hour.ago)
    client = FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread)

    WhatsappClient.stub(:new, client) { assert_equal({ attached: 1 }, WhatsappMediaFetch.sweep!) }

    assert old.reload.media_attached?
    assert fresh.reload.media_pending?
    assert_equal [ old.media_info["id"] ], client.lookups
  end

  test "a document the phone calls anything but a PDF or a photo is refused at once, never fetched" do
    payload = whatsapp_payload(:message_document, wamid: "wamid.docx").sub("avis-imposition.pdf", "cv.docm")
      .sub("application/pdf", "application/vnd.ms-word.document.macroEnabled.12")
    @line = whatsapp_line
    create(:contact, team: create(:team, phone_line: @line), phone: "+33639980041").find_or_create_conversation!

    assert_no_enqueued_jobs(only: WhatsappMediaFetchJob) { WhatsappWebhook.process(WhatsappEvent.record!(JSON.parse(payload)).id) }

    message = Message.find_by!(provider_message_id: "wamid.docx")
    assert message.media_refused?
    assert_equal "Fichier non accepté (cv.docm) : demandez un PDF ou une photo.", message.content
  end

  test "a storage failure keeps the file pending, with the error, and never stops the sweep" do
    broken = received_media
    broken.update_columns(created_at: 6.minutes.ago)
    fine = received_media
    fine.update_columns(created_at: 6.minutes.ago)
    client = FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread)
    calls = 0
    upload = ActiveStorage::Blob.method(:create_and_upload!)
    failing_once = lambda do |**args|
      calls += 1
      raise Errno::ECONNRESET if calls == 1

      upload.call(**args)
    end

    counts = WhatsappClient.stub(:new, client) { ActiveStorage::Blob.stub(:create_and_upload!, failing_once) { WhatsappMediaFetch.sweep! } }

    assert_equal({ retry: 1, attached: 1 }, counts)
    assert broken.reload.media_pending?
    assert_equal "Errno::ECONNRESET", broken.media_info["error"]
    assert fine.reload.media_attached?
  end

  test "a file for a message no team receives is said not fetched in the email, with Meta's id" do
    create(:user, role: :super_admin)
    @line = whatsapp_line(inbound_team: nil)
    receive_whatsapp(:message_image, wamid: "wamid.forwarded", from: "33639980054")

    mail = ActionMailer::Base.deliveries.last
    assert_match "non récupéré", mail.body.encoded
    assert_match "1003383421387256", mail.body.encoded
  end

  test "a message whose fetch raises (the database refusing its update) never stops the sweep" do
    messages = Array.new(2) { received_media.tap { |message| message.update_columns(created_at: 6.minutes.ago) } }
    fetches = []
    build = WhatsappMediaFetch.method(:new)
    fetch_or_raise = lambda do |message, **|
      fetches << message.id
      raise ActiveRecord::StatementInvalid, "canceling statement due to statement timeout" if fetches.one?

      build.call(message, client: FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread))
    end

    counts = WhatsappMediaFetch.stub(:new, fetch_or_raise) { WhatsappMediaFetch.sweep! }

    assert_equal({ error: 1, attached: 1 }, counts)
    assert_equal messages.map(&:id).sort, fetches.sort
  end
end
