# WhatsApp webhooks shaped as Meta sends them (test/fixtures/files/whatsapp),
# signed or not, posted or processed directly.
module WhatsappWebhooks
  APP_SECRET = "test-whatsapp-app-secret"
  VERIFY_TOKEN = "test-whatsapp-verify-token"
  PHONE_NUMBER_ID = "106540352242922"

  # The raw body of a webhook, as Meta would send it. Text given in `body`
  # goes in as is: pass non-ASCII escaped (é), as Meta does.
  def whatsapp_payload(name, **vars)
    defaults = {
      phone_number_id: PHONE_NUMBER_ID, name: "Samira H.", from: "33639980041", bsuid: "FR.1349120865530274191",
      wamid: "wamid.#{SecureRandom.hex(16)}", timestamp: Time.current.to_i, body: "Bonjour",
      context_id: "wamid.reminder", status: "delivered", reference: nil, billable: false, category: "service", code: 131026,
      event: "PAUSED", template_name: "rappel_rdv", new_category: "MARKETING",
      button_text: "Je confirme", button_payload: "confirm"
    }
    template = Rails.root.join("test/fixtures/files/whatsapp/#{name}.json.erb").read
    ERB.new(template).result_with_hash(defaults.merge(vars))
  end

  def whatsapp_signature(body, secret = APP_SECRET)
    "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret, body)}"
  end

  def with_whatsapp_secrets(app_secret: APP_SECRET, verify_token: VERIFY_TOKEN)
    previous = ENV.to_h.slice("WHATSAPP_APP_SECRET", "WHATSAPP_VERIFY_TOKEN")
    app_secret ? ENV["WHATSAPP_APP_SECRET"] = app_secret : ENV.delete("WHATSAPP_APP_SECRET")
    verify_token ? ENV["WHATSAPP_VERIFY_TOKEN"] = verify_token : ENV.delete("WHATSAPP_VERIFY_TOKEN")
    yield
  ensure
    %w[WHATSAPP_APP_SECRET WHATSAPP_VERIFY_TOKEN].each { |key| previous.key?(key) ? ENV[key] = previous[key] : ENV.delete(key) }
  end

  # Saves and processes a webhook as the request does, the signature aside.
  def receive_whatsapp(name, **vars)
    event = WhatsappEvent.record!(JSON.parse(whatsapp_payload(name, **vars)))
    WhatsappWebhook.process(event.id)
    event.reload
  end

  def whatsapp_line(**attributes)
    create(:phone_line, whatsapp_phone_number_id: PHONE_NUMBER_ID, **attributes)
  end
end
