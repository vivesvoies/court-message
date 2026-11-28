# Vonage posts the SMS our Vonage numbers receive here.
module Webhooks
  module Vonage
    class InboundMessagesController < BaseController
      def create
        if InboundMessagesService.new(vonage_params).call == :invalid
          head :bad_request
        else
          head :created
        end
      end

      private

      def vonage_params
        # Raise ActionController::ParameterMissing if any of those is missing.
        params.require(%i[to from text])

        # Whitelist accepted parameters.
        params.permit(
          [
            :to, :from, :text, :channel, :message_uuid, :timestamp, :message_type,
            { usage: %i[price currency] }, { sms: :num_messages }
          ]
        )
      end
    end
  end
end
