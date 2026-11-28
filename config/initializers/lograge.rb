Rails.application.configure do
  if !Rails.env.development? || ENV["LOGRAGE_IN_DEVELOPMENT"] == "true"
    config.lograge.enabled = true
  else
    config.lograge.enabled = false
  end

  # Which conversation list agents open ("mine" or the whole team's), to
  # learn whether the toggle is used. Only this one known value is logged:
  # other parameters may hold personal data.
  config.lograge.custom_options = lambda do |event|
    payload = event.payload
    show = payload[:params].is_a?(Hash) ? payload[:params]["show"] : nil
    payload[:controller] == "ConversationsController" && show == "mine" ? { show: } : {}
  end
end
