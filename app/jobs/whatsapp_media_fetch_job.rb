# Fetches a received WhatsApp file as soon as its message is saved (see
# WhatsappMediaFetch). A nudge only: the message's media_status is the
# truth, and the cron sweep fetches whatever this job missed or gave up on.
#
# A fetch that can be tried again (network, Meta down) is tried 5 times in
# about 6 minutes. After that the bubble says the file is late
# (« … pas encore récupérée ») and the sweep keeps trying every 10 minutes
# until Meta's id dies, 7 days after the message.
class WhatsappMediaFetchJob < ApplicationJob
  queue_as :default

  class NotYet < StandardError; end

  ATTEMPTS = 5

  retry_on NotYet, wait: :polynomially_longer, attempts: ATTEMPTS do |job, _error|
    Message.where(id: job.arguments.first).each { |message| WhatsappMediaFetchJob.gave_up!(message) }
  end
  discard_on ActiveJob::DeserializationError

  def perform(message_id)
    message = Message.find_by(id: message_id)
    return unless message

    raise NotYet if WhatsappMediaFetch.new(message).call == :retry
  end

  # The bubble says the file is late, while the sweep goes on.
  def self.gave_up!(message)
    message.with_lock("FOR NO KEY UPDATE") do
      next unless message.media_pending?

      message.provider_info = message.provider_info.merge("media" => message.media_info.merge("late" => true))
      message.content = message.media_content
      message.save!
    end
  end
end
