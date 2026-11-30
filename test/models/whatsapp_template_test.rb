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
require "test_helper"

class WhatsappTemplateTest < ActiveSupport::TestCase
  test "one row per name and language, as Meta stores them" do
    create(:whatsapp_template, name: "rappel_rdv", language: "fr", template_key: nil)

    assert_not(build(:whatsapp_template, name: "rappel_rdv", language: "fr", template_key: nil).valid?)
    assert(build(:whatsapp_template, name: "rappel_rdv", language: "ar", template_key: nil).valid?)
  end

  test "a modèle is backed by one template per language and variant" do
    create(:whatsapp_template, template_key: "rappel_rendez_vous", language: "fr")

    assert_not(build(:whatsapp_template, template_key: "rappel_rendez_vous", language: "fr").valid?)
    assert(build(:whatsapp_template, template_key: "rappel_rendez_vous", language: "fr", variant: "precision").valid?)
    assert_raises(ActiveRecord::RecordNotUnique) do
      build(:whatsapp_template, template_key: "rappel_rendez_vous", language: "fr").save(validate: false)
    end
  end

  test "keeps Meta's category and status lowercased" do
    template = create(:whatsapp_template, category: "UTILITY", status: "APPROVED")

    assert_equal(%w[utility approved], [ template.category, template.status ])
    assert_not(build(:whatsapp_template, category: "promotion").valid?)
  end

  test "only an approved utility template may be used" do
    usable = create(:whatsapp_template, template_key: "rappel_rendez_vous")
    create(:whatsapp_template, template_key: "rappel_atelier", category: "marketing")
    create(:whatsapp_template, template_key: "annulation", status: "paused")

    assert_equal(usable, WhatsappTemplate.usable_for("rappel_rendez_vous", language: "fr"))
    assert_nil(WhatsappTemplate.usable_for("rappel_atelier", language: "fr"), "re-categorised as marketing")
    assert_nil(WhatsappTemplate.usable_for("annulation", language: "fr"), "paused by Meta")
    assert_nil(WhatsappTemplate.usable_for("rappel_rendez_vous", language: "ar"))
  end
end
