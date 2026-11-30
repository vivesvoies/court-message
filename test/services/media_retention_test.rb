require "test_helper"
require_relative "../support/whatsapp_media"

class MediaRetentionTest < ActiveSupport::TestCase
  include WhatsappMedia::TestHelpers

  def fetched(at:)
    message = received_media
    WhatsappMediaFetch.new(message, client: FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread)).call
    message.update_columns(created_at: at)
    message.reload
  end

  test "deletes files older than 3 months, keeping the message and the person's caption" do
    old = fetched(at: 3.months.ago - 1.day)
    recent = fetched(at: 3.months.ago + 1.day)
    blob = old.media.blob

    assert_equal({ deleted: 1, orphans: 0 }, MediaRetention.purge!)

    old.reload
    assert old.media_deleted?
    assert_not old.media.attached?
    assert_equal "Fichier supprimé après 3 mois. Légende : « Mon attestation »", old.content
    assert_not ActiveStorage::Blob.exists?(blob.id)
    assert_not blob.service.exist?(blob.key), "the file itself is gone"
    assert recent.reload.media.attached?
  end

  test "deletes files attached to nothing for a day: a fetch or a deletion that died halfway" do
    orphan = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("x"), filename: "x.jpg", content_type: "image/jpeg")
    orphan.update_columns(created_at: 2.days.ago)
    fresh = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("y"), filename: "y.jpg", content_type: "image/jpeg")
    kept = fetched(at: 1.day.ago)
    kept.media.blob.update_columns(created_at: 2.days.ago)

    assert_equal({ deleted: 0, orphans: 1 }, MediaRetention.purge!)

    assert_not ActiveStorage::Blob.exists?(orphan.id)
    assert ActiveStorage::Blob.exists?(fresh.id), "maybe a fetch being attached"
    assert kept.reload.media.attached?
  end

  test "runs from the nightly task" do
    fetched(at: 4.months.ago)

    assert_output(/1 file\(s\) deleted after 3 months/) { Rails.application.load_tasks unless Rake::Task.task_defined?("whatsapp:purge_media"); Rake::Task["whatsapp:purge_media"].execute }
    assert_includes File.read(Rails.root.join("cron.json")), "bundle exec rake whatsapp:nightly"
    assert_includes File.read(Rails.root.join("cron.json")), "*/10 * * * * bundle exec rake whatsapp:every_ten_minutes"
  end
end
