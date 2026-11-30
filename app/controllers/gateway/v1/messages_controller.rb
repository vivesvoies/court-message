# Gateways report the outcome of claimed messages here: "submitted" once the
# modem accepted the SMS, "failed" when sending failed, and later the
# network's status report ("delivered", "undeliverable", "expired"). Which
# statuses are accepted, and in what order, is Message#record_provider_status!.
module Gateway
  module V1
    class MessagesController < BaseController
      def update
        # A gateway sends SMS only: never a status on a WhatsApp message.
        message = current_gateway.messages.sms_channel.find_by(outbound_uuid: params[:id])
        return head :not_found unless message

        code = network_code
        if message.record_provider_status!(params.require(:status), report: code && { "code" => code })
          head :ok
        else
          head :unprocessable_entity
        end
      end

      private

      # The network's TP-ST value behind a final status (0-255), which says
      # why a message was not delivered. Kept for support, never shown.
      def network_code
        code = Integer(params[:code], exception: false)
        code if code&.between?(0, 255)
      end
    end
  end
end
