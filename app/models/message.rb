# == Schema Information
#
# Table name: messages
#
#  id                   :bigint           not null, primary key
#  channel              :string           default("sms"), not null
#  channel_pinned       :boolean          default(FALSE), not null
#  claimed_at           :datetime
#  content              :string
#  event_at             :datetime
#  fields               :jsonb
#  held_at              :datetime
#  media_status         :string
#  outbound_uuid        :uuid
#  provider_info        :jsonb
#  read_at              :datetime
#  sender_type          :string           not null
#  status               :enum             default("unsent"), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  conversation_id      :bigint           not null
#  in_reply_to_id       :bigint
#  phone_line_id        :bigint
#  provider_message_id  :string
#  sender_id            :bigint           not null
#  team_template_id     :bigint
#  whatsapp_template_id :bigint
#
# Indexes
#
#  index_messages_on_conversation_id              (conversation_id)
#  index_messages_on_held_at                      (held_at) WHERE (held_at IS NOT NULL)
#  index_messages_on_in_reply_to_id               (in_reply_to_id) WHERE (in_reply_to_id IS NOT NULL)
#  index_messages_on_media_status_and_created_at  (media_status,created_at) WHERE (media_status IS NOT NULL)
#  index_messages_on_modem_message_id             (((provider_info ->> 'modem_message_id'::text))) WHERE ((provider_info ->> 'modem_message_id'::text) IS NOT NULL)
#  index_messages_on_outbound_uuid                (outbound_uuid)
#  index_messages_on_phone_line_id                (phone_line_id)
#  index_messages_on_provider_message_id          (provider_message_id) UNIQUE WHERE (provider_message_id IS NOT NULL)
#  index_messages_on_sender                       (sender_type,sender_id)
#  index_messages_on_team_template_id             (team_template_id) WHERE (team_template_id IS NOT NULL)
#  index_messages_on_unsent_sms_claimable         (phone_line_id,created_at) WHERE ((status = 'unsent'::message_status) AND ((channel)::text = 'sms'::text))
#  index_messages_on_whatsapp_template_id         (whatsapp_template_id) WHERE (whatsapp_template_id IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (conversation_id => conversations.id)
#  fk_rails_...  (in_reply_to_id => messages.id) ON DELETE => nullify
#  fk_rails_...  (phone_line_id => phone_lines.id)
#  fk_rails_...  (team_template_id => team_templates.id)
#  fk_rails_...  (whatsapp_template_id => whatsapp_templates.id)
#
class Message < ApplicationRecord
  enum :status, {
    inbound: "inbound",
    unsent: "unsent",
    submitted: "submitted",
    delivered: "delivered",
    rejected: "rejected",
    undeliverable: "undeliverable",
    expired: "expired",
    failed: "failed",
    deleted: "deleted"
  }, suffix: true

  # Which way the message went or came. The line is shared by both channels,
  # so every query of the SMS path (gateway claims, fallback, health checks,
  # status reports) selects `sms_channel`: a WhatsApp message must never be
  # claimed, re-routed or counted as an SMS. `channel_pinned` says routing
  # may no longer change it (the agent chose, or SMS took over a WhatsApp
  # send).
  enum :channel, { sms: "sms", whatsapp: "whatsapp" }, suffix: true, validate: true

  belongs_to :conversation, touch: true
  belongs_to :sender, polymorphic: true
  belongs_to :phone_line, optional: true
  # The Meta template a WhatsApp message went with, when it opened the
  # conversation. `fields` holds the modèle's values and `event_at` the
  # appointment's start: the text can be rendered again for an SMS, and the
  # appointment bounds how long the reminder may wait on WhatsApp.
  belongs_to :whatsapp_template, optional: true
  # The team's modèle it was written from (a reminder), its words in
  # `fields`: routed as a reminder, sent with its buttons.
  belongs_to :team_template, optional: true
  # The reminder a person's tap answers, by WhatsApp's context.id: in the
  # same conversation only, never "the latest one".
  belongs_to :in_reply_to, class_name: "Message", optional: true
  # Each submission to a provider (WhatsApp for now), see MessageAttempt.
  has_many :attempts, class_name: "MessageAttempt", dependent: :delete_all
  # A photo, voice note or PDF, received or sent on WhatsApp (WhatsappMedia).
  # Served only by MediaController, never by Active Storage's own routes.
  has_one_attached :media
  # Where the file stands, null for a message without one. The row is the
  # truth: the fetch job and the cron sweep work from `pending`.
  # - pending: received, not fetched from Meta yet;
  # - attached: the file is here;
  # - refused: not a type we keep, or too big (provider_info media reason);
  # - failed: Meta no longer has it, it will never come;
  # - deleted: removed after 3 months (`whatsapp:purge_media`).
  enum :media_status, { pending: "pending", attached: "attached", refused: "refused", failed: "failed", deleted: "deleted" },
    prefix: :media, validate: { allow_nil: true }
  delegate :team, to: :conversation
  after_create :associate_user_with_conversation
  after_save :update_conversation_last_message, if: :saved_change_to_conversation_id?
  before_destroy :reassign_conversation_last_message

  validates_presence_of :content

  # What the app shows as "Message non distribué": the provider or the
  # network gave up on it.
  UNDELIVERED_STATUSES = %w[failed rejected undeliverable expired].freeze

  # Statuses a provider (Vonage or one of our gateways) may report. The
  # others (inbound, unsent, deleted) are ours alone.
  PROVIDER_STATUSES = %w[submitted delivered failed rejected undeliverable expired].freeze
  # What the network said about delivery: a later "submitted" (a gateway's
  # retried ack, a webhook arriving out of order) must never undo it.
  FINAL_STATUSES = %w[delivered rejected undeliverable expired].freeze

  # Held: an agent's words waiting for the person to tap the knock
  # (WhatsappKnock), never sent as text before that.
  scope :held, -> { where.not(held_at: nil) }

  def held?
    held_at.present?
  end

  # What is known of the knock this message waits (or waited) behind: its
  # subject, its button's words, its attempt, when it left, when the
  # person's message released it. Empty for a message never held.
  def knock_info
    provider_info&.dig("held") || {}
  end

  def knock_attempt_id
    knock_info["knock_attempt_id"]
  end

  # When a held message counts as not tapped (« Pas encore lu »): a day
  # after its knock left.
  def knock_untapped_at
    knocked = knock_info["knocked_at"]
    knocked && Time.zone.parse(knocked) + WhatsappKnock::UNTAPPED_AFTER
  end

  def knock_untapped?(now = Time.current)
    held? && knock_untapped_at.present? && knock_untapped_at <= now
  end

  # A message written from a reminder modèle: it has an appointment.
  def reminder?
    team_template_id.present? && event_at.present?
  end

  def retryable?
    UNDELIVERED_STATUSES.include?(status) && !reminder_overtaken?
  end

  # A reminder WhatsApp did not deliver before its appointment came too
  # close (WhatsappFallback.give_up!): nothing is left to send.
  def reminder_overtaken?
    expired_status? && provider_info&.dig("whatsapp_fallback", "reason") == "too_late"
  end

  # How long a sent message may wait for the provider's confirmation before
  # agents are told it was not confirmed. Reports normally come within a
  # minute; past this, something went wrong (lost report, gateway down).
  DELIVERY_CONFIRMATION_WINDOW = 15.minutes

  # Sent, but no final word from the provider yet.
  def delivery_pending?
    direction == :outbound && (unsent_status? || submitted_status?)
  end

  # When a pending message stops being "on its way": counted from its
  # current attempt (a retry starts the clock again), or from its creation
  # for messages sent before attempts were recorded.
  def delivery_unconfirmed_at
    attempt_at = provider_info&.dig("submission", "at")
    (attempt_at ? Time.zone.parse(attempt_at) : created_at) + DELIVERY_CONFIRMATION_WINDOW
  end

  def delivery_unconfirmed?(now = Time.current)
    delivery_pending? && delivery_unconfirmed_at <= now
  end

  # Sent messages handed to a provider whose answer was never saved (the app
  # died mid-send): they may have gone out. `before` leaves time for the
  # answer of a send in progress. SMS only: a WhatsApp send never has an
  # outbound_uuid, its attempts say whether it went out.
  scope :unanswered_submissions, ->(before:) {
    sms_channel.unsent_status.where(outbound_uuid: nil)
      .where("provider_info->'submission'->>'at' < ?", before.utc.iso8601)
  }

  # The message whose current attempt went out with this reference (our
  # client_ref, see OutboundMessagesService#submit!).
  def self.find_by_submission_reference(reference)
    return nil if reference.blank?

    find_by("provider_info->'submission'->>'reference' = ?", reference.to_s)
  end

  # Applies a status reported by the message's provider, and what it said
  # about it (`report`: the network's code, the provider's error), kept in
  # provider_info["delivery_report"] for support. The row is locked, so two
  # callbacks racing each other cannot both read the old status: with FOR NO
  # KEY UPDATE, which does not block the foreign key check of a conversation
  # pointing at this message as its last one. Call it on a record without
  # unsaved changes (the lock reloads it). Returns false for a status no
  # provider may set or a failed save; true otherwise, including when a
  # status is ignored because it is outranked (see #outranks?).
  def record_provider_status!(new_status, report: nil)
    new_status = new_status.to_s
    return false unless PROVIDER_STATUSES.include?(new_status)

    with_lock("FOR NO KEY UPDATE") do
      next true if outranks?(new_status)

      self.provider_info = (provider_info || {}).merge("delivery_report" => report) if report.present?
      self.status = new_status
      next false unless save

      # The network's verdict on an SMS tells whether SMS reach this person.
      # (The recount filters SMS itself; this only spares a WhatsApp report the contact's lock.)
      conversation.contact.recheck_sms_refusal! if sms_channel? && Contact::SMS_VERDICT_STATUSES.include?(new_status)
      true
    end
  end

  # Readies an undelivered message to go out again, as itself (no duplicate
  # in the conversation): the failed attempt is kept in provider_info, and
  # the next submit routes it through the team's line as it is now. The
  # failover marker goes too, so this attempt can fail over in its turn.
  def prepare_retry
    info = provider_info || {}
    attempt = { "status" => status, "outbound_uuid" => outbound_uuid, "phone" => phone_line&.phone, "at" => updated_at.iso8601 }
    attempt["delivery_report"] = info["delivery_report"] if info.key?("delivery_report")
    attempt["reference"] = info.dig("submission", "reference") if info.key?("submission")
    # The old reference leaves with the old attempt: a late callback for it
    # must not be taken for the new one's.
    self.provider_info = info.except("delivery_report", "fallback", "submission").merge("attempts" => Array(info["attempts"]) + [ attempt ])
    self.phone_line = nil
    self.claimed_at = nil
    self.outbound_uuid = nil
    # WhatsApp: the next attempt gets its own id; the old one's statuses
    # stay on its attempt.
    self.provider_message_id = nil
    self.read_at = nil
  end

  broadcasts_to :conversation

  def direction
    inbound_status? ? :inbound : :outbound
  end

  # A message that carries (or carried) a file. It goes on WhatsApp only:
  # SMS can't carry it, and nothing turns it into an SMS.
  def media?
    media_status.present?
  end

  # What is known of the file: its kind ("image", "audio", "document"), the
  # person's caption, filename, Meta's id, why it was refused.
  def media_info
    provider_info&.dig("media") || {}
  end

  # The bubble's text for the file's current state, caption included.
  def media_content(status = media_status, reason: media_info["reason"])
    info = media_info
    state = if reason == "too_big" then "too_big"
    elsif status.to_s == "pending" && info["late"] then "late"
    else status
    end
    label = WhatsappMedia.label(info["kind"], state,
      voice: info["voice"] != false, filename: info["filename"])
    WhatsappMedia.content(label, info["caption"])
  end

  # When the person sent this WhatsApp message, by Meta's clock: a webhook
  # retried late is saved later than it was sent.
  def whatsapp_sent_at
    sent = provider_info&.dig("timestamp") if whatsapp_channel? && inbound_status?
    (sent && Time.zone.parse(sent)) || created_at
  end

  # Until when the agent may answer freely on WhatsApp, if this message from
  # the person opened the window and it is still open. Read from the last
  # message of a conversation: an agent's answer since then closes the cue.
  def whatsapp_reply_before(now = Time.current)
    return nil unless whatsapp_channel? && inbound_status?

    ends_at = whatsapp_sent_at + WhatsappRecipient::WINDOW
    ends_at if ends_at > now
  end

  private

  # Whether the current status must stay over the one just reported, which
  # may be late, repeated or out of order. A rank: "submitted" comes before
  # any final word from the network; "delivered" (the phone has it) is the
  # last word, and no later failure, refusal or expiry replaces it. Below
  # "delivered", the newest report wins: a modem failure retried by the
  # gateway goes back to "submitted".
  def outranks?(new_status)
    return new_status != "delivered" if delivered_status?

    new_status == "submitted" && FINAL_STATUSES.include?(status)
  end

  def associate_user_with_conversation
    if sender_type == "User"
      conversation.agents << sender unless conversation.agents.include?(sender)
    end
  end

  # Runs when the message is created or moved into a conversation. When it
  # was moved, the previous conversation must stop pointing at it too.
  def update_conversation_last_message
    old_conversation_id, _new_id = saved_change_to_conversation_id
    detach_last_message_from(Conversation.find_by(id: old_conversation_id)) if old_conversation_id

    conversation.update!(last_message: self)
  end

  # Point the conversation to the previous message (or nothing) before the
  # database sees the delete; destroying a non-last message used to clear
  # Conversation#last_message unconditionally.
  def reassign_conversation_last_message
    detach_last_message_from(conversation)
  end

  def detach_last_message_from(other_conversation)
    return unless other_conversation

    previous_id = other_conversation.messages.where.not(id: id).reorder(created_at: :desc, id: :desc).pick(:id)
    # One conditional UPDATE: only while the conversation still points at this
    # message, so a message arriving meanwhile is never replaced by an older one.
    Conversation.where(id: other_conversation.id, last_message_id: id).update_all(last_message_id: previous_id)
  end
end
