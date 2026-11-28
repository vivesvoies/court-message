require "test_helper"

class LogrageTest < ActiveSupport::TestCase
  def options_for(controller:, params:)
    event = ActiveSupport::Notifications::Event.new("process_action.action_controller", nil, nil, "id", { controller:, params: })
    Rails.application.config.lograge.custom_options.call(event)
  end

  test "logs which conversation list is open" do
    assert_equal({ show: "mine" }, options_for(controller: "ConversationsController", params: { "show" => "mine" }))
    assert_equal({}, options_for(controller: "ConversationsController", params: {}))
  end

  test "logs nothing else, even an unknown value of the same parameter" do
    assert_equal({}, options_for(controller: "ConversationsController", params: { "show" => "06 39 98 00 01" }))
    assert_equal({}, options_for(controller: "ContactsController", params: { "show" => "mine" }))
  end
end
