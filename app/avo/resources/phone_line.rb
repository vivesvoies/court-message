class Avo::Resources::PhoneLine < Avo::BaseResource
  self.includes = [ :sms_gateway, :fallback_phone_line ]

  def fields
    field :id, as: :id, link_to_record: true
    field :phone, as: :text
    field :provider, as: :select, options: PhoneLine::PROVIDERS.index_by(&:humanize)
    field :active, as: :boolean, name: "Active"
    field :default, as: :boolean
    field :sms_gateway, as: :belongs_to
    field :inbound_team, as: :belongs_to, name: "Équipe de réception principale",
      help: "Reçoit les SMS des numéros qu’aucune équipe ne connaît. Vide : ils sont envoyés par e-mail aux super admins."
    field :fallback_phone_line, as: :belongs_to, name: "Ligne de secours"
    field :fallback_after_minutes, as: :number, name: "Bascule auto après (minutes)",
      help: "Vide = pas de bascule automatique. Les messages en attente depuis plus longtemps partent par la ligne de secours."
    field :whatsapp_phone_number_id, as: :text, name: "WhatsApp : identifiant du numéro",
      help: "« Phone number ID » dans WhatsApp Manager. Les webhooks WhatsApp trouvent leur ligne par lui ; vide = pas de WhatsApp sur cette ligne."
    field :whatsapp_business_account_id, as: :text, name: "WhatsApp : identifiant du compte",
      help: "« WhatsApp Business Account ID » dans WhatsApp Manager."
    field :whatsapp_paused_at, as: :date_time, name: "WhatsApp arrêté le", readonly: true, hide_on: [ :new, :edit ],
      help: "Meta a refusé un envoi pour toute la ligne : les messages partent par SMS. Action « Relancer WhatsApp sur la ligne » une fois réglé."
    field :whatsapp_paused_reason, as: :text, name: "WhatsApp : raison de l’arrêt", readonly: true, hide_on: [ :new, :edit ]
    field :loopback_enabled, as: :boolean, name: "Test aller-retour quotidien",
      help: "La passerelle s’envoie chaque jour un SMS à elle-même (10 h – 17 h) ; une alerte Sentry part s’il ne revient pas dans l’heure."
    field :loopback_confirmed_at, as: :date_time, name: "Dernier aller-retour réussi", readonly: true, hide_on: [ :new, :edit ]
    field :modem_ok, as: :boolean, name: "Modem OK", readonly: true, hide_on: [ :new, :edit ]
    field :last_modem_check_at, as: :date_time, name: "Dernier check modem", readonly: true, hide_on: [ :new, :edit ]
    if view.show?
      field :modem_details, as: :code, language: "javascript", readonly: true, format_using: -> { value&.to_json }
    end
    field :teams, as: :has_many, hide_on: [ :new, :edit ]
  end

  def actions
    action Avo::Actions::FailOverPhoneLine
    action Avo::Actions::ResumeWhatsapp
  end
end
