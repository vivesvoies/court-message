class Avo::Resources::Contact < Avo::BaseResource
  self.includes = []

  def fields
    field :id, as: :id
    field :name, as: :text
    field :email, as: :text
    field :phone, as: :text
    field :origin, as: :select, name: "Origine", readonly: true,
      options: { "Ajouté par un agent" => "agent", "Créé par un SMS entrant" => "inbound" }
    field :preferred_channel, as: :select, name: "Canal privilégié", include_blank: "Par défaut (celui de l’équipe)",
      options: { "WhatsApp" => "whatsapp", "SMS" => "sms" }, hide_on: [ :index ]
    field :blocked_at, as: :date_time, name: "Bloqué le", readonly: true
    field :blocked_by, as: :belongs_to, name: "Bloqué par", readonly: true, hide_on: [ :index ]
    field "team", as: :text, link_to_record: true do
      record.team.name
    rescue
      false
    end
    field :created_at,
      as: :date,
      format: "yyyy-LL-dd"
    field :updated_at,
      as: :date,
      format: "yyyy-LL-dd"
    if view.show?
      field :team_id, as: :number
      field :notes_updated_at,
        as: :date,
        format: "yyyy-LL-dd"
      field :notes, as: :text
      field :notes_last_editor, as: :text
    end
  end

  def actions
    action Avo::Actions::BlockContact
    action Avo::Actions::UnblockContact
  end
end
