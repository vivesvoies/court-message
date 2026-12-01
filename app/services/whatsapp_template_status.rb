# Keeps our rows of Meta's templates (WhatsappTemplate) true to Meta, so a
# reminder never leaves with a template Meta paused, rejected or moved out
# of utility. Told four ways, all landing in `apply!`:
#
# - `sync!`, every 10 minutes (`whatsapp:sync_templates`, in the grouped
#   `whatsapp:every_ten_minutes`): reads every account's templates from
#   Meta, adds the rows we lack, and marks `disabled` a row Meta no longer
#   lists. The backstop for webhooks we never got.
# - Meta's webhooks `message_template_status_update` and
#   `template_category_update` (WhatsappWebhook), as soon as Meta decides.
# - What a delivered template was billed as (WhatsappStatusUpdate): a
#   template billed as marketing stops at its first message.
# - A send Meta refused because of the template (WhatsappProvider).
#
# A template that stops being usable (approved and utility) stops being
# used at once: ChannelRouting and WhatsappProvider read the row, and
# reminders go by SMS. Super admins are emailed once per change, after the
# commit, and SmsGatewayHealthService reports it as long as it lasts.
module WhatsappTemplateStatus
  # Meta's states, as our row keeps them. A template under appeal is still
  # refused; one being deleted, deleted or archived can't be sent.
  STATUSES = {
    "approved" => "approved", "pending" => "pending", "rejected" => "rejected", "in_appeal" => "rejected",
    "paused" => "paused", "disabled" => "disabled", "pending_deletion" => "disabled", "deleted" => "disabled",
    "archived" => "disabled", "limit_exceeded" => "disabled", "reinstated" => "approved"
  }.freeze
  # What Meta bills a template as; "marketing_lite" is still marketing.
  CATEGORIES = { "utility" => "utility", "marketing" => "marketing", "marketing_lite" => "marketing",
                 "authentication" => "authentication", "authentication_international" => "authentication" }.freeze
  # Refusals that say the template itself can't be sent any more.
  REFUSAL_STATUSES = { "132001" => "disabled", "132015" => "paused", "132016" => "disabled" }.freeze

  # Applies what Meta says to the row, under its lock. Returns whether
  # anything changed. `notify: false` when super admins are told otherwise
  # (a refused send has its own email).
  def self.apply!(template, status: nil, category: nil, source:, notify: true)
    return false unless template

    status = STATUSES[status.to_s.downcase] if status
    category = CATEGORIES[category.to_s.downcase] if category
    stopped = false
    changed = WhatsappTemplate.transaction do
      template.lock!
      was_usable = template.usable?
      template.status = status if status
      template.category = category if category
      next false unless template.changed?

      template.save!
      stopped = was_usable && !template.usable?
      true
    end
    report(template, source, notify:) if stopped
    changed
  end

  # A send refused for the template's sake (WhatsappProvider::MetaErrors).
  def self.refused!(template, code)
    status = REFUSAL_STATUSES[code.to_s]
    apply!(template, status:, source: :refusal, notify: false) if status
  end

  # A webhook about a template (`field`), from the account `account_id`.
  def self.from_webhook(field, account_id, value)
    name = value["message_template_name"].to_s
    language = value["message_template_language"].to_s
    template = WhatsappTemplate.find_by(whatsapp_business_account_id: account_id.to_s, name:, language:)
    unless template
      Rails.logger.info("WhatsApp template #{name.inspect} (#{language}) unknown here: the next sync adds it")
      return :unknown_template
    end

    case field
    when "message_template_status_update"
      # FLAGGED only warns that a pause may follow: nothing to stop yet.
      apply!(template, status: value["event"], source: :webhook) if STATUSES.key?(value["event"].to_s.downcase)
    when "template_category_update"
      apply!(template, category: value["new_category"], source: :webhook) if value["new_category"].present?
    end
    :applied
  end

  # Every account's templates, read from Meta. Returns counts.
  def self.sync!(client: WhatsappClient.new)
    counts = Hash.new(0)
    PhoneLine.where.not(whatsapp_business_account_id: nil).distinct.pluck(:whatsapp_business_account_id).each do |account_id|
      answer = client.message_templates(account_id)
      unless answer.ok?
        counts[:failed] += 1
        Sentry.capture_message("WhatsApp templates not read from Meta", level: :warning,
          fingerprint: [ "whatsapp-template-sync" ], extra: { account_id:, error: answer.error })
        next
      end

      sync_account(account_id, answer.templates, counts)
    end
    counts
  end

  def self.sync_account(account_id, templates, counts)
    seen = templates.map do |meta|
      name = meta["name"].to_s
      language = meta["language"].to_s
      template = WhatsappTemplate.find_by(whatsapp_business_account_id: account_id, name:, language:)
      if template
        counts[:changed] += 1 if apply!(template, status: meta["status"], category: meta["category"], source: :sync)
        counts[:linked] += 1 if link_to_modele!(template)
      elsif (created = create_from(account_id, meta))
        counts[:created] += 1 if created.persisted?
      end
      [ name, language ]
    end
    WhatsappTemplate.where(whatsapp_business_account_id: account_id).where.not(status: "disabled").find_each do |template|
      next if seen.include?([ template.name, template.language ])

      counts[:changed] += 1 if apply!(template, status: "deleted", source: :sync)
    end
  end

  # A template seen before its modèle was installed: it backs the modèle of
  # the same key once one exists, unless another template on the account
  # already backs it. Without this, a team given its reminders after the
  # first sync would never find their templates.
  def self.link_to_modele!(template)
    return false if template.template_key.present? || !TeamTemplate.exists?(key: template.name)
    return false if WhatsappTemplate.exists?(whatsapp_business_account_id: template.whatsapp_business_account_id,
      template_key: template.name, language: template.language, variant: template.variant)

    template.update!(template_key: template.name)
    true
  end

  # A template made in WhatsApp Manager that we don't have yet. It backs
  # the modèle of the same key (`rappel_rdv`) when none backs it yet on
  # the account; any other stays unlinked until a super admin links it in
  # Avo.
  def self.create_from(account_id, meta)
    status = STATUSES[meta["status"].to_s.downcase]
    category = CATEGORIES[meta["category"].to_s.downcase]
    return nil unless status && category && meta["name"].present? && meta["language"].present?

    key = meta["name"].to_s
    linked = TeamTemplate.exists?(key:) &&
      !WhatsappTemplate.exists?(whatsapp_business_account_id: account_id, template_key: key, language: meta["language"], variant: "standard")
    WhatsappTemplate.create(whatsapp_business_account_id: account_id, name: key, language: meta["language"],
      status:, category:, template_key: (key if linked))
  end

  def self.report(template, source, notify:)
    Rails.logger.warn("WhatsApp template #{template.name} (#{template.language}) no longer usable: #{template.status}, #{template.category}")
    Sentry.capture_message("WhatsApp template no longer usable", level: :error, fingerprint: [ "whatsapp-template-stopped", template.name ],
      extra: { template_id: template.id, status: template.status, category: template.category, source: })
    return unless notify

    ActiveRecord.after_all_transactions_commit do
      WhatsappAlertsMailer.template_stopped(template:).deliver_now
    rescue StandardError => e
      Sentry.capture_message("WhatsApp template email failed: #{e.class}", level: :error)
    end
  end
  private_class_method :sync_account, :create_from, :link_to_modele!, :report
end
