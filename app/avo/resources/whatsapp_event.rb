# WhatsApp webhooks as Meta sent them, for support: read only (see
# Avo::WhatsappEventsController). The payload holds people's messages.
class Avo::Resources::WhatsappEvent < Avo::BaseResource
  self.includes = []
  self.default_sort_column = :received_at

  def fields
    field :id, as: :id, link_to_record: true
    field :received_at, as: :date_time, name: "Reçu le", readonly: true, sortable: true
    field :processed_at, as: :date_time, name: "Traité le", readonly: true,
      help: "Vide : pas encore traité. Le cron réessaie toutes les 10 minutes ; l’erreur dit ce qui bloque."
    field :error, as: :textarea, name: "Erreur", readonly: true
    if view.show?
      field :dedup_key, as: :text, readonly: true
      field :payload, as: :code, language: "javascript", readonly: true, format_using: -> { JSON.pretty_generate(value) }
    end
  end
end
