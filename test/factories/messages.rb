# == Schema Information
#
# Table name: messages
#
#  id                   :bigint           not null, primary key
#  channel              :string           default("sms"), not null
#  channel_pinned       :boolean          default(FALSE), not null
#  claimed_at           :datetime
#  content              :string
#  event_at             :datetime
#  fields               :jsonb
#  held_at              :datetime
#  media_status         :string
#  outbound_uuid        :uuid
#  provider_info        :jsonb
#  read_at              :datetime
#  sender_type          :string           not null
#  status               :enum             default("unsent"), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  conversation_id      :bigint           not null
#  in_reply_to_id       :bigint
#  phone_line_id        :bigint
#  provider_message_id  :string
#  sender_id            :bigint           not null
#  team_template_id     :bigint
#  whatsapp_template_id :bigint
#
# Indexes
#
#  index_messages_on_conversation_id              (conversation_id)
#  index_messages_on_held_at                      (held_at) WHERE (held_at IS NOT NULL)
#  index_messages_on_in_reply_to_id               (in_reply_to_id) WHERE (in_reply_to_id IS NOT NULL)
#  index_messages_on_media_status_and_created_at  (media_status,created_at) WHERE (media_status IS NOT NULL)
#  index_messages_on_modem_message_id             (((provider_info ->> 'modem_message_id'::text))) WHERE ((provider_info ->> 'modem_message_id'::text) IS NOT NULL)
#  index_messages_on_outbound_uuid                (outbound_uuid)
#  index_messages_on_phone_line_id                (phone_line_id)
#  index_messages_on_provider_message_id          (provider_message_id) UNIQUE WHERE (provider_message_id IS NOT NULL)
#  index_messages_on_sender                       (sender_type,sender_id)
#  index_messages_on_team_template_id             (team_template_id) WHERE (team_template_id IS NOT NULL)
#  index_messages_on_unsent_sms_claimable         (phone_line_id,created_at) WHERE ((status = 'unsent'::message_status) AND ((channel)::text = 'sms'::text))
#  index_messages_on_whatsapp_template_id         (whatsapp_template_id) WHERE (whatsapp_template_id IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (conversation_id => conversations.id)
#  fk_rails_...  (in_reply_to_id => messages.id) ON DELETE => nullify
#  fk_rails_...  (phone_line_id => phone_lines.id)
#  fk_rails_...  (team_template_id => team_templates.id)
#  fk_rails_...  (whatsapp_template_id => whatsapp_templates.id)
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
