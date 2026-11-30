# Read only: these rows are written by WhatsApp's webhooks alone.
class Avo::WhatsappRecipientsController < Avo::ResourcesController
  prepend_before_action :refuse_changes, except: %i[index show]

  private

  def refuse_changes
    head :forbidden
  end
end
