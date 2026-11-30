Sentry.init do |config|
  config.dsn = "https://4fadcf943f15d1ca6827eb2510f467e0@o4507402586357760.ingest.de.sentry.io/4507402590093392"

  config.enabled_environments = %w[production staging]

  config.breadcrumbs_logger = [ :active_support_logger, :http_logger ]

  # WhatsApp rows are inserted with their values in the SQL text (insert,
  # ON CONFLICT DO NOTHING): a breadcrumb would carry people's messages,
  # names and numbers to Sentry with the next event.
  config.before_breadcrumb = lambda do |breadcrumb, _hint|
    sql = breadcrumb.data.is_a?(Hash) ? (breadcrumb.data[:sql] || breadcrumb.data["sql"]).to_s : ""
    whatsapp = breadcrumb.category.to_s.start_with?("sql") && (sql + breadcrumb.message.to_s).include?("whatsapp_")
    whatsapp ? nil : breadcrumb
  end

  # Spans carry SQL text too: WhatsApp's webhook is never traced.
  config.traces_sampler = lambda do |context|
    context.dig(:env, "PATH_INFO").to_s.start_with?("/webhooks/whatsapp") ? 0.0 : 0.05
  end
  config.profiles_sample_rate = 0.05
end
