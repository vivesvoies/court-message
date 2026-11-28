# Takes an inbound SMS, from Vonage's webhook or one of our SMS gateways, to
# where InboundRouting says it belongs, and reports what happened:
#
# - :saved: the message is in its conversation, marked unread;
# - :forwarded: not for a conversation (not a person, or nobody to receive
#   it), emailed to super admins instead;
# - :ignored: from a number its team blocked;
# - :invalid: unusable (no text).
#
# The first three are handled for good: the gateway can delete the SMS.
class InboundMessagesService
  attr_reader :message, :outcome

  def initialize(params, phone_line: nil)
    @params = params
    @routing = InboundRouting.new(from: params[:from], to: params[:to], phone_line:)
  end

  def call
    return @outcome = :invalid if @params[:text].blank? || @params[:from].blank?

    route = @routing.route
    @outcome = case route.outcome
    when :contact, :new_contact then save(route.contact)
    when :blocked then :ignored
    else forward(route.outcome)
    end
  end

  private

  def save(contact)
    ActiveRecord::Base.transaction do
      contact.save! if contact.new_record?
      conversation = contact.find_or_create_conversation!
      @message = Message.create!(
        sender: contact, conversation:, content: @params[:text], provider_info: @params,
        status: :inbound, phone_line: @routing.phone_line
      )
      conversation.mark_as_unread!
    end
    :saved
  end

  # Sent now, inside the request: if it fails, the SMS stays with its sender
  # (gateway or Vonage), which tries again, rather than being lost.
  def forward(reason)
    SystemMessagesMailer.inbound(
      sender: @params[:from].to_s, text: @params[:text].to_s, reason:,
      line_phone: @routing.phone_line&.phone, received_at: @params[:received_at] || @params[:timestamp]
    ).deliver_now
    :forwarded
  end
end
