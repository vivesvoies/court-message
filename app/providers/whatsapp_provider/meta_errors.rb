# Meta's error codes, in the four kinds that decide what follows a refused
# or failed WhatsApp send (Meta's error-code page, read on 2026-11-30):
#
# - :person (131026: no WhatsApp on the number, or an app too old): the
#   person is marked unreachable on WhatsApp; SMS takes over.
# - :window (131047: more than 24 hours since their last message, by
#   Meta's clock): routed again, which for free words means SMS.
# - :template and :account (the template, the token, the account, the
#   payment): SMS takes over and super admins are emailed; an :account
#   error switches WhatsApp off on the line, since every send would meet
#   it (PhoneLine#pause_whatsapp!).
# - :temporary (throughput, too many messages to one person, anything we
#   don't know): « Message non distribué », « Réessayer », the code kept.
class WhatsappProvider::MetaErrors
  PERSON = %w[131026].freeze
  WINDOW = %w[131047].freeze
  TEMPLATE = %w[132000 132001 132005 132007 132012 132015 132016].freeze
  ACCOUNT = %w[0 3 10 190 200 368 131005 131031 131042 131048 133010].freeze

  def self.kind(code)
    code = code.to_s
    return :person if PERSON.include?(code)
    return :window if WINDOW.include?(code)
    return :template if TEMPLATE.include?(code)
    return :account if ACCOUNT.include?(code)

    :temporary
  end

  # What a refusal tells support and super admins. Codes and ids only:
  # Meta's titles may quote a number.
  def self.report(message, attempt, kind)
    line = message.phone_line
    code = attempt.error_code
    Rails.logger.warn("WhatsApp refused message #{message.id} on line #{line&.id}: #{kind} (code #{code.inspect})")

    case kind
    when :account
      paused = line&.pause_whatsapp!(code ? "Meta error #{code}" : "WhatsApp setup: #{attempt.error_details&.dig('title')}")
      Sentry.capture_message("WhatsApp refused a send for the whole line", level: :error,
        fingerprint: [ "whatsapp-account-error", code.to_s ], extra: { phone_line_id: line&.id, code:, paused: })
      notify(line, code, kind, paused:) if paused
    when :template
      Sentry.capture_message("WhatsApp refused a template", level: :error,
        fingerprint: [ "whatsapp-template-error", code.to_s ], extra: { phone_line_id: line&.id, code:, message_id: message.id })
      notify(line, code, kind, paused: false)
    when :temporary, :not_sent
      Sentry.capture_message("WhatsApp send not distributed", level: :warning,
        fingerprint: [ "whatsapp-send-refused", kind.to_s, code.to_s ], extra: { phone_line_id: line&.id, code:, message_id: message.id })
    end
  end

  # After the commit, so a rollback never emails, and a mail server that
  # fails never undoes what was recorded.
  def self.notify(line, code, kind, paused:)
    ActiveRecord.after_all_transactions_commit do
      WhatsappAlertsMailer.refusal(phone_line: line, code:, kind: kind.to_s, paused:).deliver_now
    rescue StandardError => e
      Sentry.capture_message("WhatsApp refusal email failed: #{e.class}", level: :error)
    end
  end
  private_class_method :notify
end
