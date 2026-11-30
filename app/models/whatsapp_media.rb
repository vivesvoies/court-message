# What a file on a WhatsApp message may be, and what the thread says about
# it. A file hangs on its message (Message#media, Active Storage) and is
# only ever served by MediaController.
#
# The type is read from the bytes (Marcel), never from the name or what the
# sender's phone or Meta claims: only the types below are kept, and each is
# shown as what its bytes are (a JPEG sent "as a document" is a photo).
module WhatsappMedia
  MAX_BYTES = 20.megabytes
  # Meta refuses images above 5 MB (its media reference, 2026-11-30).
  MAX_SENT_IMAGE_BYTES = 5.megabytes
  # Meta's limit on a file's caption, which carries the agent's words.
  MAX_CAPTION_LENGTH = 1024

  # Received: detected type → how it is shown.
  RECEIVED_TYPES = {
    "image/jpeg" => "image", "image/png" => "image", "image/webp" => "image",
    "audio/ogg" => "audio", "audio/aac" => "audio", "audio/mp4" => "audio", "audio/mpeg" => "audio",
    "application/pdf" => "document"
  }.freeze
  # Sent from the composer: what Meta takes as an image, and PDF.
  SENT_TYPES = {
    "image/jpeg" => "image", "image/png" => "image", "application/pdf" => "document"
  }.freeze
  EXTENSIONS = {
    "image/jpeg" => "jpg", "image/png" => "png", "image/webp" => "webp", "audio/ogg" => "ogg", "audio/aac" => "aac",
    "audio/mp4" => "m4a", "audio/mpeg" => "mp3", "application/pdf" => "pdf"
  }.freeze
  # Shown in the page: the rest (PDF) only ever downloads.
  INLINE_TYPES = %w[image/jpeg image/png image/webp audio/ogg audio/aac audio/mp4 audio/mpeg].freeze

  # The type of the file in `io`, from its first bytes. AAC in ADTS frames
  # (WhatsApp's audio/aac) has no magic Marcel knows. An MP4 container
  # or Ogg stream received as a voice note or audio file is audio.
  def self.detect(io, whatsapp_type: nil)
    io.rewind
    head = io.read(16).to_s.b
    io.rewind
    return "audio/aac" if head.bytesize >= 2 && head.getbyte(0) == 0xFF && (head.getbyte(1) & 0xF6) == 0xF0

    type = Marcel::MimeType.for(io)
    io.rewind
    return type unless whatsapp_type == "audio"

    { "video/mp4" => "audio/mp4", "application/ogg" => "audio/ogg" }.fetch(type, type)
  end

  # What the bubble (and the conversation list, and search) says, the
  # person's caption aside. `kind` is "image", "audio" or "document".
  def self.label(kind, status, voice: true, filename: nil)
    what = case kind
    when "image" then "Photo"
    when "audio" then voice ? "Message vocal" : "Fichier audio"
    else "Document PDF"
    end
    case status.to_s
    when "pending"
      kind == "document" && filename.present? ? "Document en cours de réception\u00a0: #{filename}" : "#{what} en cours de réception…"
    when "late" then "#{what} pas encore récupéré#{'e' if kind == 'image'}\u00a0: nouvel essai toutes les 10\u00a0minutes."
    when "failed" then "#{what} non récupéré#{'e' if kind == 'image'}\u00a0: demandez à la personne de l’envoyer de nouveau."
    when "too_big" then "Fichier trop lourd (plus de 20\u00a0Mo)\u00a0: demandez une photo ou un PDF plus léger."
    when "refused" then WhatsappInboundMessage.file_refused(filename)
    when "deleted" then "Fichier supprimé après 3\u00a0mois."
    else kind == "document" && filename.present? ? "Document\u00a0: #{filename}" : what
    end
  end

  # The bubble's text: the label, then the person's own words.
  def self.content(label, caption)
    caption = caption.to_s.strip
    # Non-breaking spaces: the bubble never wraps before the colon or inside « ».
    caption.present? ? "#{label} Légende\u00a0: «\u00a0#{caption}\u00a0»" : label
  end
end
