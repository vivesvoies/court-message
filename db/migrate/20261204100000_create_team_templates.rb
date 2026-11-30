# A team's modèles with fields (« Rappel de rendez-vous », « Rappel
# d’atelier »): one wording, the fields the agent fills, and the buttons
# the person may tap. `key` names the modèle across teams; a WhatsApp
# template backs it when whatsapp_templates.template_key matches it on the
# line's account. A new table: nothing to lock.
class CreateTeamTemplates < ActiveRecord::Migration[8.1]
  def change
    create_table :team_templates do |t|
      t.references :team, null: false, foreign_key: true, index: false
      t.string :key, null: false
      t.string :title, null: false
      t.text :body, null: false
      t.jsonb :fields, null: false, default: []
      t.jsonb :buttons, null: false, default: []
      t.integer :position, null: false, default: 0
      t.timestamps
    end
    add_index :team_templates, %i[team_id key], unique: true
  end
end
