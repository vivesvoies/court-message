# Provide a webhook for message status callbacks from the provider.
class OutboundMessagesController < ApplicationController
  include VonageWebhookAuthentication

  skip_before_action :verify_authenticity_token
  skip_before_action :authenticate_user!
  skip_before_action :set_current
  skip_authorization_check

  wrap_parameters false

  def create
    status = params[:status].to_s
    # Internal statuses (inbound, unsent, deleted) never come from a callback.
    unless Message::PROVIDER_STATUSES.include?(status)
      head :unprocessable_entity
      return
    end

    @message = Message.find_by(outbound_uuid: params[:message_uuid])

    # TODO: Use a queue to fix properly
    if @message.nil?
      Sentry.capture_message("Error OutboundMessagesController, message uuid: #{params[:message_uuid]} not found")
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
