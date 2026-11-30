# Serves a message's file (a photo, voice note or PDF a person sent on
# WhatsApp, or one an agent sent). The only way to a file: Active Storage's
# own routes are off (config/application.rb), since they serve any file to
# whoever holds its URL, with no check and no log.
#
# - Only to an agent who may read the conversation (Ability).
# - Each opening is logged: who, which message, which conversation. Audio
#   is fetched in ranges as it plays: only its first range is logged.
# - Nothing is kept by the browser of a shared PC (no-store); the type is
#   the one read from the bytes, never sniffed (nosniff); whatever the file
#   holds, it can't run in our origin (sandbox CSP).
# - Photos and audio open in the page; anything else (PDF) only downloads.
class MediaController < ApplicationController
  def show
    message = Message.find(params[:message_id])
    authorize! :read, message.conversation
    raise ActiveRecord::RecordNotFound unless message.media.attached?

    blob = message.media.blob
    range = byte_range(blob)
    if range.nil? || range.begin.zero?
      Rails.logger.info("Media opened: user #{current_user.id} message #{message.id} conversation #{message.conversation_id}")
    end

    response.headers["Cache-Control"] = "no-store, private"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "sandbox; default-src 'none'"
    response.headers["Accept-Ranges"] = "bytes"
    disposition = WhatsappMedia::INLINE_TYPES.include?(blob.content_type) ? :inline : :attachment
    options = { type: blob.content_type, disposition:, filename: blob.filename.sanitized }

    if range
      response.headers["Content-Range"] = "bytes #{range.begin}-#{range.end}/#{blob.byte_size}"
      send_data blob.download_chunk(range), **options, status: :partial_content
    else
      send_data blob.download, **options
    end
  rescue ActiveStorage::FileNotFoundError
    # The row is there, the file not (a disk emptied by a deploy).
    Rails.logger.error("Media missing from storage: message #{message.id}")
    head :not_found
  end

  private

  # One range asked for (an audio player seeking), or nil for the whole file.
  def byte_range(blob)
    header = request.headers["Range"]
    return nil if header.blank?

    ranges = Rack::Utils.get_byte_ranges(header, blob.byte_size)
    ranges.first if ranges&.one? && ranges.first.size.positive?
  end
end
