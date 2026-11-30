class Avo::Resources::Team < Avo::BaseResource
  self.includes = []
  self.find_record_method = -> {
    id.to_i == 0 ? query.find_by_slug(id) : query.find(id)
  }

  def fields
    field :id, as: :id, link_to_record: true
    field :name, as: :text
    field :address, as: :text
    field :slug, as: :text, name: "Identifiant unique"
    field :phone_line, as: :belongs_to, name: "Ligne d'envoi",
      help: "Ligne (Vonage ou SIM) utilisée pour les messages sortants de l'équipe. Vide = ligne par défaut."
    field :default_channel, as: :select, name: "Canal par défaut",
      options: { "WhatsApp" => "whatsapp", "SMS" => "sms" },
      help: "Canal des contacts dont le « Canal privilégié » est « Par défaut ». WhatsApp ne sert que si la ligne de l’équipe l’a."
    field :places, as: :tags, name: "Lieux des rappels",
      help: "Tels qu’ils se lisent dans la phrase : « au Pimms Médiation, 663 rue Neper à Nîmes », « par téléphone »."
    field :created_at,
      as: :date,
      format: "yyyy-LL-dd"
    field :archived_at, as: :date_time, name: "Archivée le", readonly: true,
      help: "Vide = équipe active. Utiliser les actions « Archiver » / « Désarchiver »."
    field "Total Messages Sent", as: :number do
      record.conversations.joins(:messages).count
    rescue
      0
    end
    field "Total Users", as: :number do
      record.users.count
    rescue
      0
    end
    field "Last Message Sent At", as: :date, format: "yyyy-LL-dd HH:mm" do
      record.conversations.joins(:messages).order("messages.created_at DESC").limit(1).pluck("messages.created_at").first
    rescue
      nil
    end
    if view.show?
      field :updated_at,
      as: :date,
      format: "yyyy-LL-dd"
      field :desc, as: :text
      field :users, as: :has_many, through: :memberships, visible: -> { resource.record.users.any? }
      field :contacts, as: :has_many, visible: -> { resource.record.contacts.any? }
      field :team_templates, as: :has_many, name: "Modèles de l’équipe"
      field :conversations, as: :has_many, through: :contacts, visible: -> { resource.record.contacts.any? }
    end
  end

  def actions
    action Avo::Actions::ArchiveTeam
    action Avo::Actions::UnarchiveTeam
    action Avo::Actions::InstallReminders
  end
end
