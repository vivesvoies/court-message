# Fetches the file of a WhatsApp message a person sent (a photo, a voice
# note, a PDF) from Meta, and attaches it to the message. Run by
# WhatsappMediaFetchJob as soon as the message is saved, and by the cron
# sweep (`whatsapp:fetch_media`, every 10 minutes) for what a job missed.
#
# The row is the truth: only a `media_pending` message is fetched, and it
# leaves that state under its row lock, once:
# - attached: the file is stored and the bubble shows it;
# - refused: too big (over 20 MB, by Meta's size or while reading), or not
#   a type we keep, read from the bytes: « Fichier non accepté… »;
# - failed: Meta no longer knows the id, or 7 days have passed (Meta's id
#   is dead by then): « Photo non récupérée… ».
# Anything else (no token, network, Meta down, a hash that doesn't match)
# leaves it pending, the error and the number of tries kept in
# provider_info["media"]: the job tries again, then the sweep. Pending for
# over an hour is a health check (SmsGatewayHealthService).
#
# Two fetches at once (the job and the sweep) both download; the first to
# take the lock attaches, the second throws its copy away. No lock is held
# while talking to Meta. A crash after storing the file but before
# attaching it leaves an unattached blob, deleted by `whatsapp:purge_media`.
class WhatsappMediaFetch
  # Meta keeps a media id this long.
  MEDIA_ID_LIFETIME = 7.days
  # The sweep leaves a fresh message to its job.
  SWEEP_AFTER = 5.minutes

  # :attached, :refused, :failed, :retry (still pending), or :skipped (not
  # pending any more).
  attr_reader :outcome

  def self.sweep!(now: Time.current)
    counts = Hash.new(0)
    Message.whatsapp_channel.media_pending.where(created_at: ..SWEEP_AFTER.ago).find_each do |message|
      counts[new(message).call(now:)] += 1
    rescue StandardError => e
      # One message's trouble never holds up the others'.
      Rails.logger.error("WhatsApp media sweep failed for message #{message.id}: #{e.class}")
      Sentry.capture_message("WhatsApp media sweep failed", level: :error, extra: { message_id: message.id, error: e.class.name })
      counts[:error] += 1
    end
    counts
  end

  def initialize(message, client: WhatsappClient.new)
    @message = message
    @client = client
  end

  def call(now: Time.current)
    return @outcome = :skipped unless @message.media_pending?
    return @outcome = finish(:failed, "expired") if @message.created_at <= now - MEDIA_ID_LIFETIME

    info = @message.media_info
    meta = @client.media_info(info["id"])
    return @outcome = finish(:failed, "gone") if meta.gone?
    return @outcome = retry_later(meta.error) unless meta.ok?
    return @outcome = finish(:refused, "too_big") if meta.file_size.to_i > WhatsappMedia::MAX_BYTES

    Tempfile.create([ "whatsapp-media", ".bin" ], binmode: true) do |file|
      downloaded = @client.download_media(meta.url, file, max_bytes: WhatsappMedia::MAX_BYTES)
      next @outcome = finish(:refused, "too_big") if downloaded == :too_big
      next @outcome = retry_later(downloaded.to_s) unless downloaded == :ok

      file.flush
      next @outcome = retry_later("sha256 mismatch") unless hash_matches?(file, meta.sha256 || info["sha256"])

      type = WhatsappMedia.detect(file, whatsapp_type: info["kind"])
      kind = WhatsappMedia::RECEIVED_TYPES[type]
      next @outcome = finish(:refused, "type") unless kind

      @outcome = attach(file, type, kind)
    end
    @outcome
  rescue StandardError => e
    # Storage trouble (a bucket down), or a bug: kept on the row, tried
    # again later, reported after an hour by the health check.
    @outcome = retry_later(e.class.name)
  end

  private

  # Meta gives the hash in hex (media lookup) or base64 (webhook). A file
  # without one is taken as it is.
  def hash_matches?(file, expected)
    return true if expected.blank?

    file.rewind
    digest = Digest::SHA256.new
    while (chunk = file.read(1.megabyte))
      digest.update(chunk)
    end
    file.rewind
    [ digest.hexdigest, digest.base64digest ].include?(expected.to_s.strip)
  end

  def attach(file, type, kind)
    info = @message.media_info
    blob = ActiveStorage::Blob.create_and_upload!(io: file, filename: filename(info, type, kind), content_type: type,
      identify: false, metadata: { "identified" => true, "analyzed" => true })

    attached = Message.transaction do
      @message.lock!("FOR NO KEY UPDATE")
      next false unless @message.media_pending?

      @message.media.attach(blob)
      update(:attached, info.merge("kind" => kind).except("error", "reason"))
      true
    end
    # Fetched twice at once: the other copy is the one kept.
    blob.purge unless attached
    attached ? :attached : :skipped
  end

  # A neutral name, never the sender's, except a PDF's, which the bubble
  # shows.
  def filename(info, type, kind)
    extension = WhatsappMedia::EXTENSIONS.fetch(type)
    if kind == "document" && info["filename"].present?
      ActiveStorage::Filename.new(info["filename"]).sanitized.sub(/(\.pdf)?\z/i, ".pdf")
    else
      "#{kind == 'image' ? 'photo' : 'audio'}-#{@message.id}.#{extension}"
    end
  end

  def finish(status, reason)
    Message.transaction do
      @message.lock!("FOR NO KEY UPDATE")
      next :skipped unless @message.media_pending?

      update(status, @message.media_info.merge("reason" => reason))
      Rails.logger.warn("WhatsApp media of message #{@message.id} #{status}: #{reason}")
      status
    end
  end

  # Still pending: what went wrong is kept for support, and shows on the
  # bubble once the job has given up.
  def retry_later(error)
    Message.transaction do
      @message.lock!("FOR NO KEY UPDATE")
      next :skipped unless @message.media_pending?

      info = @message.media_info
      @message.update!(provider_info: @message.provider_info.merge(
        "media" => info.merge("error" => WhatsappClient.scrubbed(error), "tries" => info["tries"].to_i + 1)
      ))
      Rails.logger.warn("WhatsApp media of message #{@message.id} not fetched: #{WhatsappClient.scrubbed(error)}")
      :retry
    end
  end

  def update(status, info)
    @message.provider_info = @message.provider_info.merge("media" => info)
    @message.media_status = status
    @message.content = @message.media_content(status.to_s, reason: info["reason"])
    @message.save!
  end
end
