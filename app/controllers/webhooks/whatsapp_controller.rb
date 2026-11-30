# Meta's WhatsApp webhooks: messages people send to our number, and the
# statuses of the messages we send. The callback URL is set in the Meta app's
# dashboard: keep this path.
#
# - GET is Meta's subscription check: it echoes hub.challenge when
#   hub.verify_token is ours (WHATSAPP_VERIFY_TOKEN).
# - POST is authenticated by its signature alone (X-Hub-Signature-256, an
#   HMAC-SHA256 of the raw body with WHATSAPP_APP_SECRET), saved raw as a
#   WhatsappEvent, then processed (see WhatsappWebhook). Only a failed save
#   answers an error: Meta then retries for 7 days. Once saved, processing
#   errors stay with the event, which the sweep processes again.
#
# Logs and Sentry never get the payload: it holds people's messages, names
# and numbers. Only the event id is logged.
module Webhooks
  class WhatsappController < ActionController::API
    # All rejections share one fingerprint: this endpoint is public and
    # collects scanner traffic, which must not open one issue per request.
    REJECTION_FINGERPRINT = [ "whatsapp-webhook-signature-rejected" ].freeze

    wrap_parameters false

    def show
      token = ENV["WHATSAPP_VERIFY_TOKEN"].to_s
      if token.present? && params["hub.mode"] == "subscribe" &&
          ActiveSupport::SecurityUtils.secure_compare(params["hub.verify_token"].to_s, token)
        render plain: params["hub.challenge"].to_s
      else
        head :forbidden
      end
    end

    def create
      secret = ENV["WHATSAPP_APP_SECRET"].presence
      if secret.nil?
        # Unsigned webhooks are never accepted: Meta keeps them for 7 days.
        Rails.logger.error("WhatsApp app secret not configured; webhook refused")
        Sentry.capture_message("WhatsApp app secret is not configured; webhooks are refused", level: :error)
        return head :internal_server_error
      end

      body = request.raw_post
      return reject!("bad or missing signature") unless signed?(body, secret)

      payload = parse(body)
      return reject!("body is not a JSON object", status: :bad_request) unless payload

      event = save(payload, body)
      return head :internal_server_error unless event

      Rails.logger.info("WhatsApp webhook saved as event #{event.id}")
      process_event(event)
      head :ok
    end

    private

    # The signature covers the bytes Meta sent, never a re-serialization:
    # Meta escapes accents, a JSON round trip would not.
    def signed?(body, secret)
      header = request.headers["X-Hub-Signature-256"].to_s
      expected = "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret, body)}"
      header.present? && ActiveSupport::SecurityUtils.secure_compare(header, expected)
    end

    def parse(body)
      payload = JSON.parse(body)
      payload if payload.is_a?(Hash)
    rescue JSON::ParserError
      nil
    end

    # Keyed by the body's digest: a webhook Meta delivers again is saved once.
    def save(payload, body)
      WhatsappEvent.record!(payload, dedup_key: "sha256:#{Digest::SHA256.hexdigest(body)}")
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.error("WhatsApp webhook not saved: #{e.class}")
      WhatsappWebhook.report_quietly(e)
      nil
    end

    # Saved is safe: whatever goes wrong now, the sweep processes the event
    # again, so Meta gets its 200.
    def process_event(event)
      WhatsappWebhook.process(event.id)
    rescue StandardError => e
      Rails.logger.error("WhatsApp event #{event.id} left for the sweep: #{e.class}")
      WhatsappWebhook.report_quietly(e, whatsapp_event_id: event.id)
    end

    def reject!(reason, status: :unauthorized)
      Rails.logger.warn("WhatsApp webhook rejected: #{reason}")
      Sentry.capture_message("WhatsApp webhook rejected", level: :warning, fingerprint: REJECTION_FINGERPRINT,
        extra: { reason: })
      head status
    end
  end
end
