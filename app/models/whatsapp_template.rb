# A template approved by Meta, the only way to write first on WhatsApp,
# outside the 24 hours after the person's last message. Made by hand in
# WhatsApp Manager, never by the app; this row mirrors it.
#
# A modèle is not a template: agents keep any number of modèles, and only
# the few that open a conversation (the reminders) are backed by a row
# here, found by (account, template_key, language, variant). Names are
# Meta's, unique within a WhatsApp Business account. The word "template"
# appears on no agent screen.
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
class WhatsappTemplate < ApplicationRecord
  # Meta's categories. Only utility templates may be sent by the app: a
  # template Meta files under another category costs more and stops.
  CATEGORIES = %w[utility marketing authentication].freeze
  # Meta's review and enforcement states, lowercased.
  STATUSES = %w[pending approved rejected paused disabled].freeze

  # A template that messages went with stays: they point at it.
  has_many :messages, dependent: :restrict_with_error

  validates :whatsapp_business_account_id, presence: true
  validates :name, presence: true, uniqueness: { scope: %i[whatsapp_business_account_id language] }
  validates :language, presence: true
  validates :variant, presence: true
  validates :template_key, uniqueness: { scope: %i[whatsapp_business_account_id language variant] }, allow_nil: true
  validates :category, inclusion: { in: CATEGORIES }
  validates :status, inclusion: { in: STATUSES }
  normalizes :category, :status, with: ->(value) { value.to_s.strip.downcase }

  # The template that backs a modèle on a line's account, in a language,
  # when Meta lets us use it.
  def self.usable_for(phone_line, template_key, language:, variant: "standard")
    return nil if phone_line&.whatsapp_business_account_id.blank?

    find_by(whatsapp_business_account_id: phone_line.whatsapp_business_account_id,
      template_key:, language:, variant:, status: "approved", category: "utility")
  end

  def usable?
    status == "approved" && category == "utility"
  end
end
