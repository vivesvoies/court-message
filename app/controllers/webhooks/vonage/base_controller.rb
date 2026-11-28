# Webhooks Vonage calls: inbound SMS and status updates. Signed by Vonage
# (see Authentication), not by a user session, hence ActionController::API.
# Their URLs are set in the Vonage dashboard: see config/routes.rb before
# renaming anything.
module Webhooks
  module Vonage
    class BaseController < ActionController::API
      include Authentication

      wrap_parameters false
    end
  end
end
