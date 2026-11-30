# == Schema Information
#
# Table name: whatsapp_templates
#
#  id           :bigint           not null, primary key
#  category     :string           not null
#  language     :string           not null
#  name         :string           not null
#  status       :string           default("pending"), not null
#  template_key :string
#  variant      :string           default("standard"), not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#
# Indexes
#
#  index_whatsapp_templates_on_modele             (template_key,language,variant) UNIQUE WHERE (template_key IS NOT NULL)
#  index_whatsapp_templates_on_name_and_language  (name,language) UNIQUE
#
FactoryBot.define do
  factory :whatsapp_template do
    sequence(:name) { |n| "rappel_rdv_#{n}" }
    language { "fr" }
    template_key { "rappel_rendez_vous" }
    category { "utility" }
    status { "approved" }
  end
end
