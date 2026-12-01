# What Meta says about a message we sent on WhatsApp (an item of a
# webhook's `statuses`), applied to the attempt it belongs to. Runs inside
# the item's transaction (WhatsappWebhook); returns :applied, :unknown_status
# or :unknown_message.
#
# - The attempt is found by Meta's id (wamid), else by our reference
#   (biz_opaque_callback_data), which adopts the wamid: the app may have
#   died before saving Meta's answer.
# - Statuses rank, under the attempt's row lock: sent < delivered < read,
#   and a failure replaces neither delivered nor read. A status twice, late
#   or out of order changes nothing it should not. What Meta bills
#   (pricing) is kept whatever the rank.
# - The message follows only while this attempt is its current one, and
#   only while it is still a WhatsApp message: after a fallback to SMS, a
#   late "delivered" stays on the attempt, never on the SMS (the bubble
#   then says it arrived on WhatsApp too).
# - "read" is "delivered" on the message, with read_at: « Lu ».
# - "failed" never rests on the message: SMS takes over at once
#   (WhatsappFallback), or, for a person our SMS don't reach, the message
#   ends « Message non distribué ». A code about the whole line switches
#   WhatsApp off there (WhatsappProvider::MetaErrors).
# - A knock (the attempt of a held message, WhatsappKnock) never moves its
#   message: the words wait for the tap. A knock that fails hands every
#   message still held behind it to SMS.
# - The person: a send WhatsApp could not carry to their phone (131026)
#   marks them unreachable, unless they wrote since; a delivery clears it.
# - A status for a message we never sent means someone else sends with our
#   number (a stolen token): logged and reported, never applied.
class WhatsappStatusUpdate
  RANKS = { "pending" => 0, "refused" => 0, "accepted" => 0, "abandoned" => 0, "sent" => 1, "failed" => 2, "delivered" => 3, "read" => 4 }.freeze
  # A voice note listened to is a message read.
  ALIASES = { "played" => "read" }.freeze
  # Meta's codes for "this person can't get WhatsApp messages": no
  # WhatsApp on the number, or an app too old.
  UNREACHABLE_CODES = %w[131026].freeze
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  def initialize(line:, item:)
    @line = line
    @item = item
    @status = ALIASES.fetch(item["status"].to_s, item["status"].to_s)
  end

  def call
    return unknown_status unless RANKS.key?(@status) && RANKS[@status].positive?

    attempt = find_attempt
    return unknown_message unless attempt

    attempt.with_lock do
      changed = apply_to_attempt(attempt)
      apply_to_recipient(attempt.message) if changed
      apply_to_message(attempt) if changed
    end
    :applied
  end

  private

  def wamid = @item["id"].to_s.presence

  def at
    seconds = Integer(@item["timestamp"].to_s, exception: false)
    seconds ? Time.zone.at(seconds) : Time.current
  end

  def errors = Array(@item["errors"]).select { |error| error.is_a?(Hash) }

  def error_code = errors.first&.dig("code")&.to_s

  def find_attempt
    return nil unless wamid

    MessageAttempt.find_by(provider_message_id: wamid) || adopt_by_reference
  end

  def adopt_by_reference
    reference = @item["biz_opaque_callback_data"].to_s
    return nil unless reference.match?(UUID)

    attempt = MessageAttempt.find_by(reference:)
    return nil unless attempt

    # Compare-and-set: only an attempt that has no wamid yet takes this one.
    MessageAttempt.where(id: attempt.id, provider_message_id: nil).update_all(provider_message_id: wamid, updated_at: Time.current)
    attempt.reload
    attempt.provider_message_id == wamid ? attempt : nil
  end

  # Returns whether the attempt's status moved.
  def apply_to_attempt(attempt)
    pricing = @item["pricing"]
    if pricing.is_a?(Hash)
      attempt.billing_category = pricing["category"] if pricing["category"].present?
      attempt.billable = pricing["billable"] unless pricing["billable"].nil?
    end

    moved = RANKS[@status] > RANKS.fetch(attempt.status, 0)
    if moved
      attempt.status = @status
      attempt.attributes = { error_code:, error_details: errors } if @status == "failed"
    end
    attempt.save! if attempt.changed?
    stop_reclassified_template(attempt)
    moved
  end

  # A template Meta billed as anything but utility stops at its first
  # message: reminders go by SMS until a super admin sorts it out.
  def stop_reclassified_template(attempt)
    category = attempt.billing_category.to_s.downcase
    return unless %w[template knock].include?(attempt.kind) && WhatsappTemplateStatus::CATEGORIES[category].present?
    return if WhatsappTemplateStatus::CATEGORIES[category] == "utility"

    WhatsappTemplateStatus.apply!(attempt.message.whatsapp_template, category:, source: :billing)
  end

  def apply_to_recipient(message)
    recipient = recipient_for(message)
    return unless recipient

    recipient.lock!
    if @status == "failed" && UNREACHABLE_CODES.include?(error_code)
      wrote_since = recipient.last_inbound_at && recipient.last_inbound_at >= at
      recipient.unreachable_at = at unless wrote_since || (recipient.unreachable_at && recipient.unreachable_at >= at)
    elsif %w[delivered read].include?(@status) && recipient.unreachable_at && recipient.unreachable_at <= at
      recipient.unreachable_at = nil
    end
    recipient.save! if recipient.changed?
  end

  def recipient_for(message)
    message.conversation.contact.whatsapp_recipient ||
      (@item["recipient_user_id"].present? && WhatsappRecipient.find_by(phone_line: @line, bsuid: @item["recipient_user_id"])) ||
      (@item["recipient_id"].present? && WhatsappRecipient.find_by(phone_line: @line, phone: PhonyRails.normalize_number(@item["recipient_id"].to_s))) ||
      nil
  end

  def apply_to_message(attempt)
    message = attempt.message
    return failed_knock(message, attempt) if attempt.kind == "knock"
    return arrived_too(message) if message.sms_channel? && %w[delivered read].include?(@status)
    return unless message.whatsapp_channel?
    return unless current?(message, attempt)
    return failed_send(message, attempt) if @status == "failed"

    message.record_provider_status!(@status == "sent" ? "submitted" : "delivered")
    record_read(message) if @status == "read"
  end

  def failed_send(message, attempt)
    kind = WhatsappProvider::MetaErrors.kind(error_code)
    WhatsappProvider::MetaErrors.report(message, attempt, kind)
    return if WhatsappFallback.take_over!(message, attempt:, reason: kind)
    # « Rappel non remis avant le rendez-vous » stays: nothing is to be sent again.
    return if message.reminder_overtaken?

    # Already delivered, or moved on: the rank rule decides, as before.
    status = UNREACHABLE_CODES.include?(error_code) ? "undeliverable" : "failed"
    report = ({ "error" => errors.first.slice("code", "title") } if errors.any?)
    message.record_provider_status!(status, report:)
  end

  # Only a failure matters: SMS takes over the words held behind it, while
  # they are still held.
  def failed_knock(message, attempt)
    return unless @status == "failed"

    kind = WhatsappProvider::MetaErrors.kind(error_code)
    WhatsappProvider::MetaErrors.report(message, attempt, kind)
    WhatsappTemplateStatus.refused!(message.whatsapp_template, error_code) if kind == :template
    WhatsappKnock.fall_back!(attempt, reason: kind)
  end

  def record_read(message)
    message.with_lock("FOR NO KEY UPDATE") { message.update!(read_at: at) if message.read_at.nil? }
  end

  # SMS took over this message, and its WhatsApp copy reached the phone
  # after all: kept on the bubble (« Arrivé aussi sur WhatsApp à 10 h 40 »),
  # the first time only. The SMS's own status is untouched.
  def arrived_too(message)
    message.with_lock("FOR NO KEY UPDATE") do
      next if message.provider_info&.key?("whatsapp_arrived_at")

      message.update!(provider_info: (message.provider_info || {}).merge("whatsapp_arrived_at" => at.utc.iso8601))
    end
  end

  # The message's latest attempt is its current one; a message whose
  # wamid was never saved adopts it here.
  def current?(message, attempt)
    return message.provider_message_id == attempt.provider_message_id if message.provider_message_id.present?
    return false unless message.attempts.order(:id).last == attempt

    Message.where(id: message.id, provider_message_id: nil).update_all(provider_message_id: attempt.provider_message_id) == 1
  end

  def unknown_status
    Rails.logger.info("WhatsApp status #{@item['status'].inspect} not handled")
    :unknown_status
  end

  def unknown_message
    Rails.logger.warn("WhatsApp status #{@status} for a message we never sent, on line #{@line.id}")
    Sentry.capture_message("WhatsApp status for a message we never sent", level: :warning,
      fingerprint: [ "whatsapp-status-unknown-message" ], extra: { phone_line_id: @line.id, status: @status })
    :unknown_message
  end
end
