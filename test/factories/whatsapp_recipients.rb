# == Schema Information
#
# Table name: whatsapp_recipients
#
#  id              :bigint           not null, primary key
#  bsuid           :string
#  last_inbound_at :datetime
#  opt_in_source   :string
#  opted_in_at     :datetime
#  phone           :string
#  profile_name    :string
#  stopped_at      :datetime
#  unreachable_at  :datetime
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  opted_in_by_id  :bigint
#  phone_line_id   :bigint           not null
#  stopped_by_id   :bigint
#
# Indexes
#
#  index_whatsapp_recipients_on_opted_in_by_id           (opted_in_by_id)
#  index_whatsapp_recipients_on_phone_line_id_and_bsuid  (phone_line_id,bsuid) UNIQUE WHERE (bsuid IS NOT NULL)
#  index_whatsapp_recipients_on_phone_line_id_and_phone  (phone_line_id,phone) UNIQUE WHERE (phone IS NOT NULL)
#  index_whatsapp_recipients_on_stopped_by_id            (stopped_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (opted_in_by_id => users.id)
#  fk_rails_...  (phone_line_id => phone_lines.id)
#  fk_rails_...  (stopped_by_id => users.id)
#
FactoryBot.define do
  factory :whatsapp_recipient do
    phone_line
    sequence(:bsuid) { |n| "FR.#{n.to_s.rjust(16, '0')}" }
    sequence(:phone) { |n| "+3363998#{(n % 10_000).to_s.rjust(4, '0')}" }
  end
end
