require "test_helper"

class SentryTest < ActiveSupport::TestCase
  test "keeps WhatsApp rows out of breadcrumbs and traces" do
    config = Sentry.configuration
    insert = Sentry::Breadcrumb.new(category: "sql.active_record",
      data: { sql: %(INSERT INTO "whatsapp_events" ("payload") VALUES ('{"body":"Bonjour"}')) })
    other = Sentry::Breadcrumb.new(category: "sql.active_record", data: { sql: %(SELECT 1 FROM "messages") })

    assert_nil config.before_breadcrumb.call(insert, {})
    assert_equal other, config.before_breadcrumb.call(other, {})
    assert_equal 0.0, config.traces_sampler.call({ env: { "PATH_INFO" => "/webhooks/whatsapp" } })
    assert_equal 0.05, config.traces_sampler.call({ env: { "PATH_INFO" => "/teams" } })
  end
end
