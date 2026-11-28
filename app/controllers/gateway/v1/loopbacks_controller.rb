# Gateways report here that the loopback SMS they sent to their own line came
# back (see PhoneLine#request_loopback!).
module Gateway
  module V1
    class LoopbacksController < BaseController
      def create
        line = current_gateway.phone_lines.find_by(phone: PhonyRails.normalize_number(params.require(:phone)))
        return head :not_found unless line

        if line.confirm_loopback!(params.require(:code))
          head :ok
        else
          # An old or unknown code: the gateway drops it for good.
          head :unprocessable_entity
        end
      end
    end
  end
end
