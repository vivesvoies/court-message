# Evaluates the health of the SMS gateway fleet from data the gateways
# already report (last_seen_at heartbeats, per-line modem checks) and from
# the outbound queue itself. Returns a list of issues; run periodically via
# `rake sms_gateway:check_health` (see cron.json) which forwards them to
# Sentry and the logs.
#
# The SMS checks select `sms_channel`: the lines also carry WhatsApp
# messages, which fail, wait and get refused for other reasons. WhatsApp has
# checks of its own, at the end.
class SmsGatewayHealthService
  # A gateway that has not polled for this long is considered unreachable.
  GATEWAY_SEEN_TIMEOUT = 5.minutes
  # A queued message not picked up within this delay means the line is stuck.
  QUEUE_AGE_THRESHOLD = 10.minutes
  # Recent failed sends on a line above this count trigger a warning.
  FAILURE_THRESHOLD = 3
  FAILURE_WINDOW = 1.hour
  # A modem that keeps falling off USB (24 h counts sent by the gateway):
  # beyond this, the port, cable or power needs looking at before it costs a
  # morning of sending.
  MODEM_DROPS_THRESHOLD = 5
  MODEM_MINUTES_DOWN_THRESHOLD = 15
  # Messages the network (or the provider) refused within FAILURE_WINDOW:
  # a few a day are wrong numbers or phones in trouble, a burst means the
  # line itself is being refused (number blocked as spam, SIM suspended).
  REFUSAL_THRESHOLD = 3
  # A gateway message the network accepted but never reported on. Status
  # reports normally come within seconds; the service centre may keep
  # trying a phone that is off for about a day; the gateway stops waiting
  # after 3 days, after which the message stays "submitted" for good.
  REPORT_OVERDUE_AFTER = 6.hours
  REPORT_GIVEN_UP_AFTER = 3.days
  MISSING_REPORTS_THRESHOLD = 3
  # A provider answers within seconds: a message whose attempt was saved
  # this long ago without an answer was lost mid-send.
  SUBMISSION_ANSWER_TIMEOUT = 10.minutes
  # A WhatsApp webhook is processed in its request, and by the sweep within
  # 10 minutes: one still unprocessed after that hits the same error again.
  WHATSAPP_EVENT_PROCESSING_TIMEOUT = 10.minutes
  # People write every working day: this long without any webhook on a
  # WhatsApp line means Meta's webhooks no longer reach us. A provider's
  # inbound outage once went unnoticed for weeks.
  WHATSAPP_SILENCE_WORKING_DAYS = 3
  # Meta's `sent` webhook follows an accepted send within seconds: none
  # after this means webhooks no longer reach us, or the answer was lost.
  WHATSAPP_STATUS_TIMEOUT = 10.minutes
  # Older sends without a status are no longer looked at: the check has
  # rung for them for a day.
  WHATSAPP_STATUS_LOOKBACK = 24.hours
  # SMS taking over a WhatsApp message on a line without a gateway is two
  # steps (the switch, then the provider's call): one left half done.
  FALLBACK_HANDOFF_TIMEOUT = 2.minutes
  # A received file is fetched within minutes; Meta's id for it dies after
  # 7 days, so one still missing after an hour needs a look while it can
  # still be fetched.
  WHATSAPP_MEDIA_FETCH_TIMEOUT = 1.hour
  # Jobs (Turbo broadcasts, media fetches) are picked up within a second
  # by Solid Queue's worker inside Puma: one waiting this long means the
  # worker is not running, and threads no longer update by themselves.
  JOB_QUEUE_TIMEOUT = 5.minutes

  Issue = Struct.new(:severity, :subject, :message) do
    def to_s
      "[#{severity}] #{subject}: #{message}"
    end
  end

  def issues
    stale_gateways + broken_modems + unstable_modems + failed_loopbacks + stuck_queues + stale_claims + failure_streaks +
      refusal_streaks + missing_reports + unanswered_submissions + orphaned_lines +
      unprocessed_whatsapp_events + silent_whatsapp_lines + lost_whatsapp_answers + whatsapp_sends_without_status +
      paused_whatsapp_lines + whatsapp_budgets + unfinished_whatsapp_fallbacks + unfetched_whatsapp_media +
      ephemeral_media_storage + stuck_jobs + failed_jobs + unusable_whatsapp_templates + overdue_reminder_expiries +
      untapped_knocks + stuck_held_messages + unusable_knocks
  end

  private

  # Gateways with active lines that stopped polling: Pi off, network down or
  # daemon dead.
  def stale_gateways
    SmsGateway.joins(:phone_lines).where(phone_lines: { active: true }).distinct
      .where("sms_gateways.last_seen_at IS NULL OR sms_gateways.last_seen_at < ?", GATEWAY_SEEN_TIMEOUT.ago)
      .map do |gateway|
        last_seen = gateway.last_seen_at ? "last seen #{gateway.last_seen_at.iso8601}" : "never seen"
        Issue.new(:error, "gateway #{gateway.name}", "not polling (#{last_seen})")
      end
  end

  # Lines whose gateway polls fine but whose modem reports trouble (or stopped
  # reporting): SIM/modem/antenna problem while the Pi itself is alive.
  def broken_modems
    reachable_gateway_ids = SmsGateway.where(last_seen_at: GATEWAY_SEEN_TIMEOUT.ago..).ids

    PhoneLine.active.where(provider: "sms_gateway", sms_gateway_id: reachable_gateway_ids).filter_map do |line|
      if line.modem_ok == false
        error = line.modem_details&.dig("error")
        Issue.new(:error, "line #{line.phone}", "modem reported unhealthy#{": #{error}" if error}")
      elsif line.modem_check_stale?
        Issue.new(:warning, "line #{line.phone}", "no modem check received since #{line.last_modem_check_at&.iso8601 || 'ever'}")
      end
    end
  end

  # Modems that came back, but keep dropping off: broken_modems only sees the
  # moment of the check, these outages happen between two checks.
  def unstable_modems
    PhoneLine.active.where(provider: "sms_gateway").filter_map do |line|
      drops = line.modem_details&.dig("drops_24h").to_i
      minutes = line.modem_details&.dig("minutes_down_24h").to_i
      next if drops < MODEM_DROPS_THRESHOLD && minutes < MODEM_MINUTES_DOWN_THRESHOLD

      Issue.new(:warning, "line #{line.phone}",
        "modem out of reach #{drops} time(s), #{minutes} minute(s) in total, over the last 24 hours")
    end
  end

  # Lines whose daily loopback SMS never came back: something between the
  # app and the network is broken (SIM suspended, operator blocking, inbound
  # lost), even if every other check is green.
  def failed_loopbacks
    PhoneLine.active.select(&:loopback_overdue?).map do |line|
      Issue.new(:error, "line #{line.phone}",
        "loopback SMS asked for at #{line.loopback_requested_at.iso8601} never came back: the line may not send or receive")
    end
  end

  # Dispatched messages nobody claimed: the daemon for that line is not
  # picking up work.
  def stuck_queues
    per_line_issues(
      Message.sms_channel.unsent_status.where(claimed_at: nil).where.not(outbound_uuid: nil)
        .where(created_at: ..QUEUE_AGE_THRESHOLD.ago)
    ) do |line, messages|
      oldest = messages.map(&:created_at).min
      Issue.new(:error, "line #{line.phone}", "#{messages.size} queued message(s) unclaimed, oldest since #{oldest.iso8601}")
    end
  end

  # Claimed but never acknowledged past the claim timeout: the modem accepted
  # the claim but could not finish sending. These are NOT re-routed
  # automatically (the SMS may have left the modem) — a human must decide.
  def stale_claims
    per_line_issues(
      Message.sms_channel.unsent_status.where(claimed_at: ..SmsGateway::CLAIM_TIMEOUT.ago)
    ) do |line, messages|
      Issue.new(:error, "line #{line.phone}",
        "#{messages.size} claimed message(s) never acknowledged (possible duplicate risk, manual action required)")
    end
  end

  # Repeated modem-reported failures.
  def failure_streaks
    per_line_issues(
      Message.sms_channel.failed_status.where.not(claimed_at: nil).where(updated_at: FAILURE_WINDOW.ago..)
    ) do |line, messages|
      next if messages.size < FAILURE_THRESHOLD

      Issue.new(:warning, "line #{line.phone}", "#{messages.size} failed sends in the last #{FAILURE_WINDOW.inspect}")
    end
  end

  # Bursts of messages the network or the provider refused, on any active
  # line: the modem sent them fine, so failure_streaks stays silent, yet
  # nobody receives anything. This is how a line gets blocked (Vonage,
  # November 2026).
  def refusal_streaks
    per_line_issues(
      Message.sms_channel.where(sender_type: "User", status: %w[rejected undeliverable expired])
        .where(updated_at: FAILURE_WINDOW.ago..).merge(PhoneLine.active).joins(:phone_line)
    ) do |line, messages|
      next if messages.size < REFUSAL_THRESHOLD

      codes = messages.filter_map { |message| message.provider_info&.dig("delivery_report", "code") }
      detail = codes.tally.sort_by { |code, count| [ -count, code ] }.map { |code, count| format("0x%02X×%d", code, count) }.join(", ")
      Issue.new(:error, "line #{line.phone}",
        "#{messages.size} messages refused by the network in the last #{FAILURE_WINDOW.inspect}#{" (network status #{detail})" if codes.any?}")
    end
  end

  # Gateway messages still waiting for their status report long after it
  # should have come: reports are not getting through (modem setting lost,
  # status port down), so delivery is unknown.
  def missing_reports
    per_line_issues(
      Message.sms_channel.submitted_status.joins(:phone_line)
        .where(phone_lines: { provider: "sms_gateway", active: true })
        .where(updated_at: REPORT_GIVEN_UP_AFTER.ago..REPORT_OVERDUE_AFTER.ago)
    ) do |line, messages|
      next if messages.size < MISSING_REPORTS_THRESHOLD

      oldest = messages.map(&:updated_at).min
      Issue.new(:warning, "line #{line.phone}",
        "#{messages.size} sent messages without a status report for over #{REPORT_OVERDUE_AFTER.inspect}, oldest since #{oldest.iso8601}")
    end
  end

  # Messages handed to a provider whose answer was never saved (the app died
  # mid-send). They may have gone out: never resent automatically.
  def unanswered_submissions
    per_line_issues(Message.unanswered_submissions(before: SUBMISSION_ANSWER_TIMEOUT.ago)) do |line, messages|
      consequence = if line.sms_gateway_provider?
        # The gateway only receives messages that have a uuid.
        "they never reached the gateway, so resending them is safe"
      else
        "they may have gone out, check before resending"
      end
      Issue.new(:error, "line #{line.phone}",
        "#{messages.size} message(s) handed to the provider without its answer being saved: #{consequence}")
    end
  end

  # Misconfiguration guard: an active sms_gateway line without a gateway can
  # queue messages forever with nothing to claim them.
  def orphaned_lines
    PhoneLine.active.where(provider: "sms_gateway", sms_gateway_id: nil).map do |line|
      Issue.new(:error, "line #{line.phone}", "sms_gateway line has no gateway attached; queued messages can never be sent")
    end
  end

  # Webhooks saved but not processed: a processing bug, or a line whose
  # phone_number_id we don't know. The event's error names the item.
  def unprocessed_whatsapp_events
    events = WhatsappEvent.unprocessed.where(received_at: ..WHATSAPP_EVENT_PROCESSING_TIMEOUT.ago)
    count = events.count
    return [] if count.zero?

    [ Issue.new(:error, "whatsapp",
      "#{count} webhook(s) unprocessed for over #{WHATSAPP_EVENT_PROCESSING_TIMEOUT.inspect}, " \
      "oldest received at #{events.minimum(:received_at).iso8601} (see whatsapp_events.error)") ]
  end

  # WhatsApp lines that heard nothing from Meta for 3 working days: no
  # message, no status. Silence is what an outage of the webhooks looks like.
  def silent_whatsapp_lines(now = Time.current)
    since = working_days_before(now, WHATSAPP_SILENCE_WORKING_DAYS)
    PhoneLine.active.where.not(whatsapp_phone_number_id: nil).filter_map do |line|
      next if whatsapp_webhook_since?(line, since)

      Issue.new(:warning, "line #{line.phone}",
        "no WhatsApp webhook since #{since.iso8601} (#{WHATSAPP_SILENCE_WORKING_DAYS} working days): check the webhook in the Meta app")
    end
  end

  def whatsapp_webhook_since?(line, since)
    about_line = { entry: [ { changes: [ { value: { metadata: { phone_number_id: line.whatsapp_phone_number_id } } } ] } ] }
    WhatsappEvent.where(received_at: since..).where("payload @> ?::jsonb", about_line.to_json).exists?
  end

  # WhatsApp sends whose answer from Meta was lost (a timeout, a crash):
  # they may have gone out, so nothing resends them. Agents see
  # « Ce message est peut-être déjà parti. » with « Réessayer ».
  def lost_whatsapp_answers
    attempts = MessageAttempt.pending.where(created_at: ..WhatsappProvider::ANSWER_LOST_AFTER.ago)
    whatsapp_attempt_issues(attempts) do |line, count|
      Issue.new(:error, "line #{line&.phone || 'unknown'}",
        "#{count} WhatsApp send(s) without Meta's answer for over #{WhatsappProvider::ANSWER_LOST_AFTER.inspect}: " \
        "they may have gone out, agents may resend them by hand")
    end
  end

  # Sends Meta accepted that no status webhook followed: every send tests
  # the way back, so webhooks that stopped arriving show as soon as we send.
  def whatsapp_sends_without_status
    attempts = MessageAttempt.where(status: "accepted", created_at: WHATSAPP_STATUS_LOOKBACK.ago..WHATSAPP_STATUS_TIMEOUT.ago)
    whatsapp_attempt_issues(attempts) do |line, count|
      Issue.new(:error, "line #{line&.phone || 'unknown'}",
        "#{count} WhatsApp send(s) accepted by Meta without any status webhook for over #{WHATSAPP_STATUS_TIMEOUT.inspect}: " \
        "check the webhook in the Meta app")
    end
  end

  def whatsapp_attempt_issues(attempts, &block)
    attempts.joins(:message).group("messages.phone_line_id").count.map do |line_id, count|
      block.call(PhoneLine.find_by(id: line_id), count)
    end
  end

  # Lines where Meta refused a send for the whole account: WhatsApp is off
  # there until a super admin clears it.
  def paused_whatsapp_lines
    PhoneLine.active.where.not(whatsapp_paused_at: nil).map do |line|
      Issue.new(:error, "line #{line.phone}",
        "WhatsApp switched off since #{line.whatsapp_paused_at.iso8601} (#{line.whatsapp_paused_reason}): messages go by SMS")
    end
  end

  # The month's WhatsApp spend: a warning from 80 %, an error at 100 %,
  # when paid sends stop. Super admins are emailed once for each.
  def whatsapp_budgets
    WhatsappSpend.where(month: WhatsappSpend.month_of(Time.current)).includes(:phone_line).filter_map do |spend|
      level = if spend.ratio >= 1 then :exhausted
      elsif spend.ratio >= WhatsappSpend::WARN_RATIO then :warning
      end
      next unless level

      notify_budget(spend, level)
      Issue.new(level == :exhausted ? :error : :warning, "line #{spend.phone_line.phone}",
        "WhatsApp spend at #{(spend.ratio * 100).round} % of the month's budget (#{spend.cents.round} of #{WhatsappSpend.budget_cents.round} cents)" \
        "#{': paid sends stopped' if level == :exhausted}")
    end
  end

  # Claimed first, so two runs never email twice; given back if the email
  # fails, so the next run tries again.
  def notify_budget(spend, level)
    column = level == :exhausted ? :exhausted_at : :warned_at
    return unless WhatsappSpend.where(id: spend.id, column => nil).update_all(column => Time.current) == 1

    WhatsappAlertsMailer.budget(phone_line: spend.phone_line, spend:, level:).deliver_now
  rescue StandardError => e
    WhatsappSpend.where(id: spend.id).update_all(column => nil)
    Sentry.capture_message("WhatsApp budget email failed: #{e.class}", level: :error)
  end

  # SMS that took over a WhatsApp message on a line without a gateway, and
  # never reached the SMS provider (the app died between the two steps).
  def unfinished_whatsapp_fallbacks
    per_line_issues(
      Message.sms_channel.unsent_status.where(outbound_uuid: nil)
        .where("provider_info->'whatsapp_fallback' IS NOT NULL AND provider_info->'submission' IS NULL")
        .where(updated_at: ..FALLBACK_HANDOFF_TIMEOUT.ago)
    ) do |line, messages|
      Issue.new(:error, "line #{line.phone}",
        "#{messages.size} message(s) switched from WhatsApp to SMS but never handed to the SMS provider: resending them is safe")
    end
  end

  # Files people sent that never arrived: still pending after an hour (the
  # job and the sweep keep failing), or failed for good this week.
  def unfetched_whatsapp_media
    per_line_issues(
      Message.whatsapp_channel.where(media_status: %w[pending failed])
        .where(created_at: WhatsappMediaFetch::MEDIA_ID_LIFETIME.ago..WHATSAPP_MEDIA_FETCH_TIMEOUT.ago)
    ) do |line, messages|
      pending = messages.count(&:media_pending?)
      # Gone at Meta (the person deleted it) can't be fixed: a warning.
      Issue.new(pending.positive? ? :error : :warning, "line #{line.phone}",
        "#{messages.size} WhatsApp file(s) not fetched for over #{WHATSAPP_MEDIA_FETCH_TIMEOUT.inspect} " \
        "(#{pending} still tried, #{messages.size - pending} given up; Meta drops them after 7 days): " \
        "see provider_info media error")
    end
  end

  # Files kept on Scalingo's disk, which each deploy and restart empties,
  # while a line receives WhatsApp files: in production only
  # (config.x.media_storage_must_last); staging accepts the loss.
  def ephemeral_media_storage
    return [] unless Rails.configuration.x.media_storage_must_last == true && ActiveStorage::Blob.service.is_a?(ActiveStorage::Service::DiskService)
    return [] unless PhoneLine.active.where.not(whatsapp_phone_number_id: nil).exists?

    [ Issue.new(:error, "storage", "files are stored on the container's disk, emptied at each deploy: " \
      "set ACTIVE_STORAGE_SERVICE to the bucket in France") ]
  end

  # Templates that back a modèle, on an account a line sends from, that
  # Meta no longer lets us use (paused, rejected, disabled, in review, or
  # filed under another category): reminders go by SMS meanwhile, and
  # people our SMS don't reach get none. Super admins were emailed once.
  def unusable_whatsapp_templates
    accounts = PhoneLine.active.where.not(whatsapp_phone_number_id: nil).where.not(whatsapp_business_account_id: nil)
      .distinct.pluck(:whatsapp_business_account_id)
    # One row per (account, modèle, language, variant): the unique index.
    WhatsappTemplate.where(whatsapp_business_account_id: accounts).where.not(template_key: nil).reject(&:usable?).map do |template|
      Issue.new(template.status == "pending" && template.category == "utility" ? :warning : :error, "WhatsApp template #{template.name}",
        "not usable (#{template.status}, #{template.category}) since #{template.updated_at.iso8601}: its reminders go by SMS; " \
        "if Meta deleted it for good, clear its « clé du modèle » in Avo")
    end
  end

  # Reminders past their time-to-live that the cron should have handed to
  # SMS by now: `whatsapp:every_ten_minutes` is not running.
  def overdue_reminder_expiries
    overdue = MessageAttempt.where(kind: "template", status: WhatsappReminderExpiry::OPEN_ATTEMPT_STATUSES)
      .where(expires_at: WhatsappReminderExpiry::LOOKBACK.ago..(WhatsappReminderExpiry::GRACE + 20.minutes).ago)
      .joins(:message).merge(Message.whatsapp_channel.where(status: WhatsappFallback::TAKEABLE_STATUSES))
    whatsapp_attempt_issues(overdue) do |line, count|
      Issue.new(:error, "line #{line&.phone || 'unknown'}",
        "#{count} WhatsApp reminder(s) past their time-to-live not handed to SMS: is whatsapp:every_ten_minutes running?")
    end
  end

  # Accounts that have knock templates, none of which Meta lets us use
  # (paused, in review, filed as marketing): « par WhatsApp » is no longer
  # offered for free text there.
  def unusable_knocks
    PhoneLine.active.where.not(whatsapp_phone_number_id: nil).where.not(whatsapp_business_account_id: nil).filter_map do |line|
      knocks = WhatsappTemplate.where(whatsapp_business_account_id: line.whatsapp_business_account_id, name: WhatsappKnock.template_names)
      next if knocks.none? || WhatsappKnock.template_for(line)

      Issue.new(:warning, "line #{line.phone}",
        "no WhatsApp knock usable (#{knocks.map { |knock| "#{knock.name}: #{knock.status}, #{knock.category}" }.join('; ')}): " \
        "free text goes by SMS only when the window is closed")
    end
  end

  # Held messages whose knock nobody tapped for a day: agents see « Pas
  # encore lu » and may send them by SMS; many of them mean the knock no
  # longer reaches people (blocked, or the template changed).
  def untapped_knocks
    held = Message.held.where("provider_info->'held'->>'knocked_at' <= ?", WhatsappKnock::UNTAPPED_AFTER.ago.utc.iso8601)
    per_line_issues(held) do |line, messages|
      Issue.new(:warning, "line #{line.phone}",
        "#{messages.size} message(s) held for over #{WhatsappKnock::UNTAPPED_AFTER.inspect} behind a WhatsApp knock nobody tapped: " \
        "agents see « Pas encore lu » and may send them by SMS")
    end
  end

  # Held messages the sweep should have dealt with: a knock that never
  # left, or words a tap released that were never sent.
  # `whatsapp:every_ten_minutes` is not running, or keeps failing.
  def stuck_held_messages
    late = 20.minutes.ago
    held = Message.held.where(held_at: ..late).where("provider_info->'held'->>'knock_attempt_id' IS NULL")
    released = Message.whatsapp_channel.unsent_status.where(held_at: nil)
      .where("provider_info->'held'->>'released_at' < ?", late.utc.iso8601)
      .where.not(id: MessageAttempt.where.not(kind: "knock").select(:message_id))
    per_line_issues(held.or(released)) do |line, messages|
      Issue.new(:error, "line #{line.phone}",
        "#{messages.size} held WhatsApp message(s) neither knocked for nor sent after release: is whatsapp:every_ten_minutes running?")
    end
  end

  # Solid Queue's worker, inside Puma, stopped or never started.
  def stuck_jobs
    return [] unless solid_queue?

    oldest = SolidQueue::ReadyExecution.minimum(:created_at)
    return [] unless oldest && oldest <= JOB_QUEUE_TIMEOUT.ago

    [ Issue.new(:error, "jobs", "#{SolidQueue::ReadyExecution.count} job(s) waiting since #{oldest.iso8601}: " \
      "Solid Queue's worker is not running in Puma (check SOLID_QUEUE_IN_PUMA and the web logs)") ]
  end

  # Jobs that raised: kept by Solid Queue, seen by nobody otherwise.
  def failed_jobs
    return [] unless solid_queue?

    count = SolidQueue::FailedExecution.where(created_at: 1.day.ago..).count
    return [] if count.zero?

    [ Issue.new(:warning, "jobs", "#{count} job(s) failed in the last 24 hours (solid_queue_failed_executions)") ]
  end

  def solid_queue?
    ActiveJob::Base.queue_adapter_name.to_s == "solid_queue"
  end

  # The same time of day, `count` weekdays (Monday to Friday) earlier.
  def working_days_before(time, count)
    time = time.in_time_zone
    while count.positive?
      time -= 1.day
      count -= 1 unless time.saturday? || time.sunday?
    end
    time
  end

  def per_line_issues(scope, &block)
    scope.where.not(phone_line_id: nil).includes(:phone_line)
      .group_by(&:phone_line)
      .filter_map { |line, messages| block.call(line, messages) }
  end
end
