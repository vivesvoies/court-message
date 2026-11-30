# == Schema Information
#
# Table name: messages
#
#  id              :bigint           not null, primary key
#  channel         :string           default("sms"), not null
#  channel_pinned  :boolean          default(FALSE), not null
#  claimed_at      :datetime
#  content         :string
#  outbound_uuid   :uuid
#  provider_info   :jsonb
#  sender_type     :string           not null
#  status          :enum             default("unsent"), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  conversation_id :bigint           not null
#  phone_line_id   :bigint
#  sender_id       :bigint           not null
#
# Indexes
#
#  index_messages_on_conversation_id       (conversation_id)
#  index_messages_on_modem_message_id      (((provider_info ->> 'modem_message_id'::text))) WHERE ((provider_info ->> 'modem_message_id'::text) IS NOT NULL)
#  index_messages_on_outbound_uuid         (outbound_uuid)
#  index_messages_on_phone_line_id         (phone_line_id)
#  index_messages_on_sender                (sender_type,sender_id)
#  index_messages_on_unsent_sms_claimable  (phone_line_id,created_at) WHERE ((status = 'unsent'::message_status) AND ((channel)::text = 'sms'::text))
#
# Foreign Keys
#
#  fk_rails_...  (conversation_id => conversations.id)
#  fk_rails_...  (phone_line_id => phone_lines.id)
#
FactoryBot.define do
  factory :inbound_message, class: "Message" do
    sender { create(:contact) }
    conversation { sender.build_conversation }
    content { Faker::TvShows::BojackHorseman.tongue_twister.strip }
    status { :inbound }
  end

  factory :outbound_message, class: "Message" do
    sender { create(:user) }
    conversation
    content { Faker::TvShows::BojackHorseman.tongue_twister.strip }
  end
end
