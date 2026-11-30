# == Schema Information
#
# Table name: message_attempts
#
#  id                  :bigint           not null, primary key
#  billable            :boolean
#  billing_category    :string
#  channel             :string           not null
#  error_code          :string
#  error_details       :jsonb
#  expires_at          :datetime
#  kind                :string           not null
#  price_cents         :decimal(10, 4)
#  reference           :uuid             not null
#  status              :string           default("pending"), not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  message_id          :bigint           not null
#  provider_message_id :string
#
# Indexes
#
#  index_message_attempts_on_message_id            (message_id)
#  index_message_attempts_on_provider_message_id   (provider_message_id) UNIQUE WHERE (provider_message_id IS NOT NULL)
#  index_message_attempts_on_reference             (reference) UNIQUE
#  index_message_attempts_one_pending_per_message  (message_id) UNIQUE WHERE ((status)::text = 'pending'::text)
#
# Foreign Keys
#
#  fk_rails_...  (message_id => messages.id)
#
FactoryBot.define do
  factory :message_attempt do
    message { association :outbound_message, channel: :whatsapp }
    channel { "whatsapp" }
    kind { "text" }
  end
end
