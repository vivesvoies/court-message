# Meta's templates, as WhatsApp Manager holds them. Rows are added and
# their status and category kept up to date from Meta every 10 minutes
# (WhatsappTemplateStatus); a super admin links a template to a modèle by
# its « clé du modèle ».
class Avo::Resources::WhatsappTemplate < Avo::BaseResource
  self.title = :name

  def fields
    field :id, as: :id, link_to_record: true
    field :name, as: :text, name: "Nom chez Meta"
    field :language, as: :text, name: "Langue"
    field :whatsapp_business_account_id, as: :text, name: "Compte WhatsApp Business"
    field :template_key, as: :text, name: "Clé du modèle",
      help: "La clé du modèle de l’équipe qu’il porte (rappel_rdv, rappel_atelier). Vide : il ne sert à aucun rappel."
    field :variant, as: :text, name: "Variante"
    field :status, as: :select, name: "État chez Meta", options: WhatsappTemplate::STATUSES.index_by(&:itself), readonly: true,
      help: "Mis à jour depuis Meta toutes les 10 minutes. Seul un modèle « approved » et « utility » sert."
    field :category, as: :select, name: "Catégorie chez Meta", options: WhatsappTemplate::CATEGORIES.index_by(&:itself), readonly: true
    field :updated_at, as: :date_time, name: "Mis à jour", readonly: true
  end
end
