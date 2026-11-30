# Sends, once each and in order, the held messages a person's message just
# released (WhatsappKnock.release!). A nudge only: the message's row is the
# truth, WhatsappProvider sends a message once whatever runs it, and the
# cron sweep (WhatsappKnock.sweep!) sends what this job missed.
class WhatsappReleaseJob < ApplicationJob
  queue_as :default

  discard_on ActiveJob::DeserializationError

  def perform(message_ids)
    Message.where(id: message_ids).order(:id).each { |message| WhatsappKnock.send_released!(message) }
  end
end
