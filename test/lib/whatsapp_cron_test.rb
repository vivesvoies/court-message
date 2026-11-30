require "test_helper"
require "rake"

# Scalingo refuses a deploy whose cron.json has more than 5 tasks.
class WhatsappCronTest < ActiveSupport::TestCase
  test "cron.json stays within Scalingo's 5 tasks" do
    assert_operator JSON.parse(File.read(Rails.root.join("cron.json")))["jobs"].size, :<=, 5
  end

  test "the grouped tasks run every step even when one fails" do
    Rails.application.load_tasks if Rake::Task.tasks.none? { |t| t.name == "whatsapp:every_ten_minutes" }
    ran = []
    Rake::Task["whatsapp:process_events"].stub(:invoke, -> { ran << :process; raise "boom" }) do
      Rake::Task["whatsapp:fetch_media"].stub(:invoke, -> { ran << :fetch }) do
        assert_raises(RuntimeError) { Rake::Task["whatsapp:every_ten_minutes"].execute }
      end
    end
    assert_equal [ :process, :fetch ], ran
  end
end
