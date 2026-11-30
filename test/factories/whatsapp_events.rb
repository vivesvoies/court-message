# == Schema Information
#
# Table name: whatsapp_events
#
#  id            :bigint           not null, primary key
#  dedup_key     :string
#  error         :text
#  handled_items :jsonb            not null
#  payload       :jsonb            not null
#  processed_at  :datetime
#  received_at   :datetime         not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#
# Indexes
#
#  index_whatsapp_events_on_dedup_key    (dedup_key) UNIQUE WHERE (dedup_key IS NOT NULL)
#  index_whatsapp_events_on_received_at  (received_at)
#  index_whatsapp_events_unprocessed     (received_at) WHERE (processed_at IS NULL)
#
FactoryBot.define do
  factory :whatsapp_event do
    payload { { "object" => "whatsapp_business_account", "entry" => [] } }
    received_at { Time.current }
  end
end
