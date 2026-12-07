# == Schema Information
#
# Table name: whatsapp_templates
#
#  id                           :bigint           not null, primary key
#  category                     :string           not null
#  language                     :string           not null
#  name                         :string           not null
#  status                       :string           default("pending"), not null
#  template_key                 :string
#  variant                      :string           default("standard"), not null
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  whatsapp_business_account_id :string           not null
#
# Indexes
#
#  index_whatsapp_templates_on_meta_name  (whatsapp_business_account_id,name,language) UNIQUE
#  index_whatsapp_templates_on_modele     (whatsapp_business_account_id,template_key,language,variant) UNIQUE WHERE (template_key IS NOT NULL)
#
FactoryBot.define do
  factory :whatsapp_template do
    whatsapp_business_account_id { "102290129340398" }
    sequence(:name) { |n| "rappel_rdv_#{n}" }
    language { "fr" }
    template_key { "rappel_rendez_vous" }
    category { "utility" }
    status { "approved" }
  end
end
