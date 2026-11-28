# Gateways push SMS received on their SIM cards here. Same persistence as the
# public InboundMessagesController (Vonage webhook), through
# InboundMessagesService, but token-authenticated and with a gateway-shaped
# payload.
module Gateway
  module V1
    class InboundMessagesController < BaseController
      def create
        # Idempotency: the daemon retries until it gets a definitive answer,
        # so a 201 lost to a network timeout must not create a duplicate.
        return head :created if already_received?

        if InboundMessagesService.new(inbound_params, phone_line: receiving_line).call == :invalid
          # Unusable as is: acknowledge with an error the gateway should not
          # retry (it logs the SMS before deleting it).
          head :unprocessable_entity
        else
          # Saved, forwarded to super admins, or ignored (blocked number):
          # handled for good, the SMS can leave the SIM.
          head :created
        end
      end

      private

      def inbound_params
        # Raise ActionController::ParameterMissing if any of those is missing.
        params.require(%i[from text])

        params.permit(:to, :from, :text, :received_at, :modem_message_id)
          .merge(channel: "sms", sms_gateway: current_gateway.name)
      end

      def already_received?
        params[:modem_message_id].present? &&
          Message.inbound_status.where("provider_info->>'modem_message_id' = ?", params[:modem_message_id]).exists?
      end

      # The SIM/line the SMS arrived on, matched by the "to" number when the
      # gateway provides it.
      def receiving_line
        return nil if params[:to].blank?

        current_gateway.phone_lines.find_by(phone: PhonyRails.normalize_number(params[:to]))
      end
    end
  end
end
