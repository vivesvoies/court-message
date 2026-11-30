# == Schema Information
#
# Table name: contacts
#
#  id                    :bigint           not null, primary key
#  blocked_at            :datetime
#  email                 :string
#  name                  :string
#  notes                 :text
#  notes_updated_at      :datetime
#  origin                :string           default("agent"), not null
#  phone                 :string
#  preferred_channel     :string
#  sms_refused_at        :datetime
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  blocked_by_id         :bigint
#  created_by_id         :bigint
#  notes_last_editor_id  :bigint
#  team_id               :bigint           not null
#  whatsapp_recipient_id :bigint
#
# Indexes
#
#  index_contacts_on_blocked_by_id          (blocked_by_id)
#  index_contacts_on_created_by_id          (created_by_id)
#  index_contacts_on_notes_last_editor_id   (notes_last_editor_id)
#  index_contacts_on_phone                  (phone)
#  index_contacts_on_team_id                (team_id)
#  index_contacts_on_team_id_and_phone      (team_id,phone) UNIQUE
#  index_contacts_on_whatsapp_recipient_id  (whatsapp_recipient_id) WHERE (whatsapp_recipient_id IS NOT NULL)
#  index_contacts_unidentified_by_team      (team_id) WHERE (((origin)::text = 'inbound'::text) AND ((name IS NULL) OR ((name)::text = ''::text)) AND (blocked_at IS NULL))
#
# Foreign Keys
#
#  fk_rails_...  (blocked_by_id => users.id)
#  fk_rails_...  (created_by_id => users.id)
#  fk_rails_...  (notes_last_editor_id => users.id)
#  fk_rails_...  (team_id => teams.id)
#  fk_rails_...  (whatsapp_recipient_id => whatsapp_recipients.id)
#

FactoryBot.define do
  factory :contact do
    email { Faker::Internet.email }
    name { Faker::Name.name }
    phone { Faker::PhoneNumber.cell_phone_in_e164 }
    team

    trait :with_conversation do
      conversation
    end
  end
end
