require "test_helper"
require_relative "../support/whatsapp_media"

class WhatsappMediaFetchJobTest < ActiveJob::TestCase
  include WhatsappMedia::TestHelpers

  test "fetches the file" do
    message = received_media
    WhatsappClient.stub(:new, FakeMediaClient.new(bytes: media_fixture("photo.jpg").binread)) do
      WhatsappMediaFetchJob.perform_now(message.id)
    end

    assert message.reload.media_attached?
  end

  test "tries again later while Meta fails, then says the file is late and leaves it to the sweep" do
    message = received_media
    client = FakeMediaClient.new(info: :error)

    WhatsappClient.stub(:new, client) do
      perform_enqueued_jobs(only: WhatsappMediaFetchJob) do
        WhatsappMediaFetchJob.perform_later(message.id)
      end
    end

    assert_equal WhatsappMediaFetchJob::ATTEMPTS, client.lookups.size
    message.reload
    assert message.media_pending?, "the sweep goes on"
    assert_equal "Photo pas encore récupérée : nouvel essai toutes les 10 minutes. Légende : « Mon attestation »",
      message.content
  end

  test "a refused file is not tried again" do
    message = received_media
    client = FakeMediaClient.new(bytes: media_fixture("page.jpg").binread)

    WhatsappClient.stub(:new, client) do
      perform_enqueued_jobs(only: WhatsappMediaFetchJob) { WhatsappMediaFetchJob.perform_later(message.id) }
    end

    assert_equal 1, client.lookups.size
    assert message.reload.media_refused?
  end

  test "a message gone since is nothing to do" do
    assert_nothing_raised { WhatsappMediaFetchJob.perform_now(0) }
  end
end
