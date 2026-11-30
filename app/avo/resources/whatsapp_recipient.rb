# A person on a line as WhatsApp knows them: agreement, stop, window and
# reachability. Read only (see Avo::WhatsappRecipientsController).
class Avo::Resources::WhatsappRecipient < Avo::BaseResource
  self.includes = [ :phone_line ]

  def fields
    field :id, as: :id, link_to_record: true
    field :phone_line, as: :belongs_to, name: "Ligne", readonly: true
    field :phone, as: :text, name: "Numéro", readonly: true
    field :bsuid, as: :text, name: "Identifiant WhatsApp (BSUID)", readonly: true
    field :profile_name, as: :text, name: "Nom affiché sur WhatsApp", readonly: true
    field :last_inbound_at, as: :date_time, name: "Dernier message reçu", readonly: true
    field :opted_in_at, as: :date_time, name: "Accord le", readonly: true
    field :opt_in_source, as: :text, name: "Accord par", readonly: true
    field :stopped_at, as: :date_time, name: "Arrêt demandé le", readonly: true
    field :unreachable_at, as: :date_time, name: "Injoignable depuis", readonly: true
    # Their contacts, as text: an association field would let Avo attach a
    # contact to this person, and hand it their agreement and window.
    field :contact_list, as: :text, name: "Contacts", only_on: :show do
      record.contacts.includes(:team).map { |contact| "#{contact} (#{contact.team.name}, ##{contact.id})" }.join(", ")
    end
  end
end
