# Vonage posts the status of the messages we sent through it here.
module Webhooks
  module Vonage
    class StatusesController < BaseController
      def create
        status = params[:status].to_s
        # Internal statuses (inbound, unsent, deleted) never come from a callback.
        unless Message::PROVIDER_STATUSES.include?(status)
          head :unprocessable_entity
          return
        end

        # A callback without a uuid would otherwise match any message that has
        # none yet (inbound ones, sends in progress).
        # Vonage sends SMS only: never a status on a WhatsApp message.
        @message = (Message.sms_channel.find_by(outbound_uuid: params[:message_uuid]) if params[:message_uuid].present?) || unanswered_submission

        # The callback can beat OutboundMessagesService, which saves the uuid
        # only after Vonage answered. Anything but a 2xx makes Vonage try
        # again later.
        if @message.nil?
          Sentry.capture_message("Vonage status for an unknown message", level: :warning,
            fingerprint: [ "vonage-status-unknown-message" ], extra: { message_uuid: params[:message_uuid] })
          head :too_early
          return
        end

        if @message.record_provider_status!(status, report: delivery_report)
          head :ok
        else
          head :bad_request
        end
      end

      private

      # The app died (or the callback won the race) before the message's
      # Vonage uuid was saved: the reference we sent as client_ref still
      # names the attempt. Adopt the uuid, so later callbacks match directly.
      def unanswered_submission
        return nil if params[:message_uuid].blank?

        message = Message.sms_channel.find_by_submission_reference(params[:client_ref])
        return nil unless message

        # Compare-and-set: only a message that still has no uuid adopts this one.
        adopted = Message.where(id: message.id, outbound_uuid: nil).update_all(outbound_uuid: params[:message_uuid]) == 1
        message.reload if adopted
      end

      # Why the provider gave up on the message, and the network it was handed
      # to, as Vonage sends them with a final status ("error": {"title": 1340,
      # "detail": "…"}, "destination": {"network_code": "20801"}). Kept for
      # support, never shown; nil when the callback carries neither.
      def delivery_report
        error = params[:error].respond_to?(:permit) ? params[:error].permit(:title, :detail, :type).to_h : {}
        network = params[:destination].respond_to?(:permit) ? params[:destination].permit(:network_code).to_h : {}
        { "error" => error.presence, "network_code" => network["network_code"].presence }.compact.presence
      end
    end
  end
end
