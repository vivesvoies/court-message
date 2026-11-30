# A team's modèle with fields (« Rappel de rendez-vous »). Its wording is
# the one Meta approved: change it only with the template in WhatsApp
# Manager, which is why it is shown, not edited. Fields and buttons are shown, not edited: their ids are what
# taps and messages keep.
class Avo::Resources::TeamTemplate < Avo::BaseResource
  self.title = :title
  self.includes = [ :team ]

  def fields
    field :id, as: :id, link_to_record: true
    field :team, as: :belongs_to, name: "Équipe"
    field :title, as: :text, name: "Titre"
    field :key, as: :text, name: "Clé (nom du modèle WhatsApp)",
      help: "Le modèle WhatsApp dont la « clé du modèle » est celle-ci porte ce rappel quand la fenêtre de discussion est fermée."
    field :body, as: :textarea, name: "Texte", readonly: true,
      help: "Mot pour mot le texte approuvé par Meta : il part tel quel par SMS et sur WhatsApp. Il ne change qu’avec le modèle chez Meta."
    field :position, as: :number, name: "Ordre"
    field :fields, as: :code, language: "javascript", readonly: true, name: "Champs", format_using: -> { JSON.pretty_generate(value) }
    field :buttons, as: :code, language: "javascript", readonly: true, name: "Boutons", format_using: -> { JSON.pretty_generate(value) }
  end
end
