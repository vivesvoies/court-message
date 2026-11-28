module MessagesHelper
  # The status shown under a message. A message still waiting for its
  # provider's confirmation is "on its way" for DELIVERY_CONFIRMATION_WINDOW,
  # then "not confirmed": it may still arrive, but agents should know.
  def message_status_label(message)
    return t("messages.status.#{message.status}") unless message.delivery_pending?

    message.delivery_unconfirmed? ? t("messages.status.unconfirmed") : t("messages.status.submitted")
  end

  # Statuses that call for the agent's attention get a warning icon: not
  # delivered, or not confirmed.
  def message_status_warning?(message)
    message.retryable? || message.delivery_unconfirmed?
  end
end
