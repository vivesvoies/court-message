# == Schema Information
#
# Table name: phone_lines
#
#  id                           :bigint           not null, primary key
#  active                       :boolean          default(TRUE), not null
#  default                      :boolean          default(FALSE), not null
#  fallback_after_minutes       :integer
#  last_modem_check_at          :datetime
#  loopback_code                :string
#  loopback_confirmed_at        :datetime
#  loopback_enabled             :boolean          default(FALSE), not null
#  loopback_requested_at        :datetime
#  modem_details                :jsonb
#  modem_ok                     :boolean
#  phone                        :string           not null
#  provider                     :string           default("vonage"), not null
#  whatsapp_paused_at           :datetime
#  whatsapp_paused_reason       :string
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  fallback_phone_line_id       :bigint
#  inbound_team_id              :bigint
#  sms_gateway_id               :bigint
#  whatsapp_business_account_id :string
#  whatsapp_phone_number_id     :string
#
# Indexes
#
#  index_phone_lines_on_fallback_phone_line_id    (fallback_phone_line_id)
#  index_phone_lines_on_inbound_team_id           (inbound_team_id)
#  index_phone_lines_on_phone                     (phone) UNIQUE
#  index_phone_lines_on_single_default            (default) UNIQUE WHERE ("default" = true)
#  index_phone_lines_on_sms_gateway_id            (sms_gateway_id)
#  index_phone_lines_on_whatsapp_phone_number_id  (whatsapp_phone_number_id) UNIQUE WHERE (whatsapp_phone_number_id IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (fallback_phone_line_id => phone_lines.id)
#  fk_rails_...  (inbound_team_id => teams.id)
#  fk_rails_...  (sms_gateway_id => sms_gateways.id)
#
FactoryBot.define do
  factory :phone_line do
    phone { Faker::PhoneNumber.cell_phone_in_e164 }
    provider { "vonage" }

    factory :gateway_phone_line do
      provider { "sms_gateway" }
      sms_gateway

      # Gateway polling and modem registered, as reported by a live daemon.
      trait :online do
        sms_gateway { association :sms_gateway, last_seen_at: Time.current }
        modem_ok { true }
        last_modem_check_at { Time.current }
      end
    end
  end
end
