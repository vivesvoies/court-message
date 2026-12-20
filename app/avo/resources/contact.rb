class Avo::Resources::Contact < Avo::BaseResource
  self.includes = []

  def fields
    field :id, as: :id
    field :name, as: :text
    field :email, as: :text
    field :phone, as: :text, required: false, nullable: true # a named sender has none
    field :sender_name, as: :text, name: "Nom d’expéditeur", nullable: true, readonly: -> { view.edit? },
      help: "Pour un expéditeur qui écrit sous un nom (ImmerFacile), à la place du numéro : ses SMS arrivent alors dans la conversation de ce contact, au lieu d’être envoyés aux super admins par email. Se choisit à la création, sans numéro ; ne se modifie plus ensuite."
    field :origin, as: :select, name: "Origine", readonly: true,
      options: { "Ajouté par un agent" => "agent", "Créé par un SMS entrant" => "inbound" }
    field :blocked_at, as: :date_time, name: "Bloqué le", readonly: true
    field :blocked_by, as: :belongs_to, name: "Bloqué par", readonly: true, hide_on: [ :index ]
    # The team is chosen when a super admin creates a contact (a named sender).
    field :team, as: :belongs_to, name: "Équipe", only_on: :new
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
