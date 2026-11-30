# The held message and its knock: an agent's own words for a person whose
# WhatsApp window is closed. Meta lets us write first only with a template,
# so the words wait here (`held_at`) while a utility template, the knock,
# asks the person to open them: « Pimms Médiation Nîmes : votre conseiller
# vous a répondu au sujet de {{sujet}}. » with « Lire la réponse ». Their
# tap, or anything else they write, opens the window, and the held words go
# at once as free text. The agent chose it in the composer (« Texte libre
# par WhatsApp »); it never carries an invitation.
#
# - One bubble: the knock is an attempt of the held message (kind `knock`),
#   never a message of its own. Its statuses stay on the attempt.
# - One waiting knock per person (WhatsappRecipient, all teams of the
#   line): a message held while a knock waits joins it
#   (provider_info["held"]["knock_attempt_id"]), nothing more is sent, and
#   all are released, in order, on the tap.
# - Release (`release!`) runs in the transaction that records the person's
#   message, under their row lock: one conditional UPDATE takes the
#   messages out of held, and only then, after the commit, a job sends each
#   once (WhatsappReleaseJob). WhatsappProvider never sends a held message
#   as text, and allows one pending attempt per message: a tap received
#   twice, a tap and a text at once, the job and the sweep together, send
#   the words once.
# - The knock refused or failed (no WhatsApp on the number, a template Meta
#   stopped, anything else): SMS takes over each message held behind it,
#   once (WhatsappFallback.take_over!, which matches a held message only),
#   or, for a person our SMS don't reach, « Message non distribué » and the
#   conversation unread.
# - Not tapped after 24 hours: the bubble says « Pas encore lu : la personne
#   n’a pas appuyé sur le bouton » and offers « Envoyer par SMS ». Nothing
#   is sent by itself: the knock may still be tapped, and the SMS would
#   then carry the same words twice. The health check counts them.
# - The sweep (`sweep!`, in `whatsapp:every_ten_minutes`) sends what a job
#   missed, and hands to SMS a held message whose knock never left (the app
#   died between saving it and sending its knock).
module WhatsappKnock
  # What the knock says the message is about: a closed list, from twelve
  # months of PIMMS's messages. The last is the default.
  SUBJECTS = [
    "votre rendez-vous", "un atelier", "votre recherche d’emploi", "une formation", "vos démarches",
    "un document à nous transmettre", "votre compte en ligne", "votre accompagnement"
  ].freeze
  DEFAULT_SUBJECT = "votre accompagnement".freeze
  # The templates that can knock, by Meta's name, in order of preference,
  # with the words of their button. Only one approved as utility is used:
  # Meta filed `message_en_attente` under marketing at once. The order can
  # be changed with WHATSAPP_KNOCK_TEMPLATES (names, comma-separated).
  TEMPLATES = { "reponse_en_attente" => "Lire la réponse", "message_en_attente" => "Lire le message" }.freeze
  PARAMETER = "sujet".freeze
  # The bubble says the person has not tapped after this.
  UNTAPPED_AFTER = 24.hours
  # A held message with no knock this long after it was written: its send
  # died before reaching Meta.
  KNOCK_LOST_AFTER = 10.minutes
  # A released message the job should have sent by now.
  RELEASE_LATE_AFTER = 2.minutes
  # Knocks that no longer wait: a tap can't come for them.
  STOPPED_STATUSES = %w[refused failed abandoned].freeze

  # Names we don't know the button of are left out.
  def self.template_names
    configured = ENV["WHATSAPP_KNOCK_TEMPLATES"].to_s.split(",").map(&:strip) & TEMPLATES.keys
    configured.presence || TEMPLATES.keys
  end

  # The knock usable on a line's account, if Meta approved one as utility.
  def self.template_for(phone_line)
    return nil if phone_line&.whatsapp_business_account_id.blank?

    names = template_names
    usable = WhatsappTemplate.where(whatsapp_business_account_id: phone_line.whatsapp_business_account_id, name: names,
      language: TeamTemplate::LANGUAGE, status: "approved", category: "utility").index_by(&:name)
    names.lazy.filter_map { |name| usable[name] }.first
  end

  def self.subject(value)
    SUBJECTS.include?(value.to_s) ? value.to_s : DEFAULT_SUBJECT
  end

  # Makes an unsaved message held, behind the knock `template`.
  def self.hold(message, template:, subject:, now: Time.current)
    message.held_at = now
    message.provider_info = (message.provider_info || {}).merge(
      "held" => { "subject" => self.subject(subject), "button" => TEMPLATES[template.name] }.compact
    )
  end

  # The messages held for a person on their line, oldest first.
  def self.held_for(recipient)
    Message.held.where(phone_line_id: recipient.phone_line_id).joins(conversation: :contact)
      .where("contacts.whatsapp_recipient_id = ? OR contacts.phone = ?", recipient.id, recipient.phone)
      .order(:held_at, :id)
  end

  # The knock still waiting for this person, which a new held message joins.
  # Read under the person's lock. A knock nobody tapped for a day no longer
  # waits: the new message knocks again, with its own subject (the cap per
  # person still applies).
  def self.waiting_attempt(recipient, except:, now: Time.current)
    ids = held_for(recipient).where.not(id: except.id).filter_map(&:knock_attempt_id)
    MessageAttempt.where(id: ids, kind: "knock", created_at: (now - UNTAPPED_AFTER)..)
      .where.not(status: STOPPED_STATUSES).order(:id).first
  end

  # Records on the held message the knock it waits behind.
  def self.behind!(message, attempt)
    held = message.knock_info.merge("knock_attempt_id" => attempt.id, "knocked_at" => attempt.created_at.utc.iso8601)
    message.update!(provider_info: (message.provider_info || {}).merge("held" => held))
  end

  # The person wrote (a tap or anything else) and their window is open:
  # every message held for them leaves held, in one UPDATE, under their
  # row lock (the caller's), and is sent after the commit. Returns the ids.
  def self.release!(recipient, now: Time.current)
    ids = held_for(recipient).pluck(:id)
    return [] if ids.empty?

    released = Message.where(id: ids, channel: "whatsapp").where.not(held_at: nil).update_all([ <<~SQL.squish, now.utc.iso8601, now ])
      held_at = NULL,
      provider_info = jsonb_set(COALESCE(provider_info, '{}'::jsonb), '{held,released_at}', to_jsonb(?::text)),
      updated_at = ?
    SQL
    return [] if released.zero?

    ActiveRecord.after_all_transactions_commit do
      WhatsappReleaseJob.perform_later(ids)
    rescue StandardError => e
      # Released: the sweep sends them within 10 minutes.
      Rails.logger.warn("WhatsApp release not queued for messages #{ids.inspect}: #{e.class}")
    end
    ids
  end

  # A released message, sent once as free text. A knock whose answer was
  # lost is settled first, as « Réessayer » settles one: the tap came, so
  # it went out.
  def self.send_released!(message, provider: WhatsappProvider.new)
    return nil unless message && released?(message)

    Message.transaction do
      message.attempts.pending.where(kind: "knock").lock.each { |attempt| attempt.update!(status: "abandoned") }
    end
    provider.submit(message, kind: "text")
  end

  def self.released?(message)
    message.whatsapp_channel? && message.unsent_status? && !message.held? && message.knock_info["released_at"].present?
  end

  # The knock `attempt` was refused or failed: SMS takes over each message
  # held behind it, once. Locks in WhatsApp's order: the attempt (the
  # caller's), then the person, then each message (take_over!'s UPDATE).
  # Returns what happened to the attempt's own message.
  def self.fall_back!(attempt, reason:)
    message = attempt.message
    lock_recipient(message)
    behind = Message.held.where("provider_info->'held'->>'knock_attempt_id' = ?", attempt.id.to_s).order(:id).to_a
    outcomes = behind.to_h { |held| [ held.id, WhatsappFallback.take_over!(held, attempt:, reason:) ] }
    outcomes[message.id]
  end

  # The person the knock went to, row-locked. Its own message may have gone
  # by SMS since (« Envoyer par SMS »): the line is then the team's
  # WhatsApp line, not the SMS one.
  def self.lock_recipient(message)
    line = message.whatsapp_channel? ? message.phone_line : PhoneLine.whatsapp_line_for(message.conversation.team)
    WhatsappRecipient.for_contact(message.conversation.contact, line)&.lock!
  end

  # A knock whose answer was lost stays pending: once nothing is held
  # behind it any more (SMS took the words over), nothing will settle it,
  # so it is settled here, as « Réessayer » settles one. A late webhook
  # still lands on it. Call with the attempt locked.
  def self.settle_lost!(attempt)
    return unless attempt&.kind == "knock" && attempt.pending?
    return if Message.held.where("provider_info->'held'->>'knock_attempt_id' = ?", attempt.id.to_s).exists?

    attempt.update!(status: "abandoned")
  end

  # Every 10 minutes: what a job or a crash left. Returns counts.
  def self.sweep!(now: Time.current)
    counts = Hash.new(0)
    late_releases(now).find_each do |message|
      result = send_released!(message)
      counts[:sent] += 1 if result
    rescue StandardError => e
      counts[:failed] += 1
      WhatsappWebhook.report_quietly(e, message_id: message.id)
    end
    lost_knocks(now).find_each do |message|
      # Only while still held: a tap may have released it since it was read.
      counts[:sms] += 1 if WhatsappFallback.take_over!(message, attempt: nil, reason: :knock_not_sent, held: true)
    rescue StandardError => e
      counts[:failed] += 1
      WhatsappWebhook.report_quietly(e, message_id: message.id)
    end
    stopped_knocks.find_each do |attempt|
      Message.transaction do
        attempt.lock!
        counts[:sms] += 1 if fall_back!(attempt, reason: :knock_failed)
      end
    rescue StandardError => e
      counts[:failed] += 1
      WhatsappWebhook.report_quietly(e, message_attempt_id: attempt.id)
    end
    counts
  end

  # Released, never sent as text: the job did not run.
  def self.late_releases(now)
    Message.whatsapp_channel.unsent_status.where(held_at: nil)
      .where("provider_info->'held'->>'released_at' < ?", (now - RELEASE_LATE_AFTER).utc.iso8601)
      .where.not(id: MessageAttempt.where.not(kind: "knock").select(:message_id))
  end

  # Held without a knock: the send died before its attempt was saved.
  def self.lost_knocks(now)
    Message.held.whatsapp_channel.unsent_status.where(held_at: ..(now - KNOCK_LOST_AFTER))
      .where("provider_info->'held'->>'knock_attempt_id' IS NULL")
  end

  # Knocks refused or failed with messages still held behind them.
  def self.stopped_knocks
    ids = Message.held.pluck(Arel.sql("(provider_info->'held'->>'knock_attempt_id')::bigint")).compact.uniq
    MessageAttempt.where(id: ids, kind: "knock", status: %w[refused failed])
  end
  private_class_method :late_releases, :lost_knocks, :stopped_knocks
end
