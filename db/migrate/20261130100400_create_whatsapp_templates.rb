# The Meta side of a modèle: a wording Meta approved, under its name and
# language. Meta's names are unique within a WhatsApp Business account,
# hence the account in both keys. A modèle is backed by at most one template
# per account, language and variant; most modèles have none and still work, by SMS and inside the
# WhatsApp window.
class CreateWhatsappTemplates < ActiveRecord::Migration[8.1]
  def change
    create_table :whatsapp_templates do |t|
      t.string :whatsapp_business_account_id, null: false
      t.string :name, null: false
      t.string :language, null: false
      t.string :template_key
      t.string :variant, null: false, default: "standard"
      t.string :category, null: false
      t.string :status, null: false, default: "pending"
      t.timestamps
    end
    add_index :whatsapp_templates, [ :whatsapp_business_account_id, :name, :language ], unique: true,
      name: "index_whatsapp_templates_on_meta_name"
    add_index :whatsapp_templates, [ :whatsapp_business_account_id, :template_key, :language, :variant ], unique: true,
      where: "template_key IS NOT NULL", name: "index_whatsapp_templates_on_modele"
  end
end
