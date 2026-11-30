# Files (received and sent) are kept 3 months, then deleted every night by
# `whatsapp:purge_media`. The message stays, its text replaced by
# « Fichier supprimé après 3 mois. » (the person's caption kept, as their
# other words are).
#
# Each message is switched to `deleted` and its attachment row removed in
# one transaction; the file itself is deleted after the commit. A crash in
# between leaves a blob attached to nothing: the same run's second step,
# or the next night's, deletes every blob left unattached for a day (also
# those of a fetch that died before attaching).
module MediaRetention
  KEEP_FOR = 3.months
  ORPHAN_AFTER = 1.day

  def self.purge!(now: Time.current)
    deleted = 0
    Message.media_attached.where(created_at: ..now - KEEP_FOR).find_each do |message|
      blob = Message.transaction do
        message.lock!("FOR NO KEY UPDATE")
        next unless message.media_attached?

        attachment = message.media_attachment
        message.media_status = "deleted"
        message.content = message.media_content
        message.save!
        attachment&.delete
        attachment&.blob
      end
      next unless blob

      blob.purge
      deleted += 1
    end
    { deleted:, orphans: purge_orphans!(now:) }
  end

  def self.purge_orphans!(now: Time.current)
    count = 0
    ActiveStorage::Blob.unattached.where(created_at: ..now - ORPHAN_AFTER).find_each do |blob|
      blob.purge
      count += 1
    end
    count
  end
end
