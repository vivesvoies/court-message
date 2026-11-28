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

        @message = Message.find_by(outbound_uuid: params[:message_uuid]) || unanswered_submission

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
        message = Message.find_by_submission_reference(params[:client_ref])
        return nil unless message && message.outbound_uuid.nil? && params[:message_uuid].present?

        message.update_columns(outbound_uuid: params[:message_uuid])
        message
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
