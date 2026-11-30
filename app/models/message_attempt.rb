# One submission of a message to a provider: the request, and what the
# provider said about it afterwards. Only WhatsApp sends record attempts
# for now; SMS attempts stay in messages.provider_info.
#
# - `reference` is ours, unique, sent along with the request
#   (biz_opaque_callback_data): a status webhook finds the attempt by it
#   even when the provider's answer was lost.
# - `provider_message_id` is the provider's id (wamid), unique: a status
#   webhook received twice lands once.
# - `pending` means inserted, the provider's answer not recorded. It is the
#   lock against sending twice: nothing automatic resubmits a message that
#   has one, and the database allows one per message.
# - Statuses keep landing here after the message fell back to SMS: a late
#   "delivered" says the WhatsApp copy arrived too, never that the SMS did.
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
class MessageAttempt < ApplicationRecord
  CHANNELS = %w[sms whatsapp].freeze
  # What was sent: free text or buttons inside the window, a Meta template,
  # or the knock that asks the person to open a held message.
  KINDS = %w[text media interactive template knock].freeze
  # pending: no answer from the provider yet (also after a timeout);
  # refused: the provider said no at once, nothing was sent;
  # accepted: the provider took it, with its id; then what its webhooks say;
  # abandoned: its answer was lost, and an agent sent the message again
  # (a late webhook may still move it on, never the message).
  STATUSES = %w[pending refused accepted abandoned sent delivered read failed].freeze

  belongs_to :message

  # Known before the insert, so the request can carry it.
  attribute :reference, :string, default: -> { SecureRandom.uuid }

  validates :channel, inclusion: { in: CHANNELS }
  validates :kind, inclusion: { in: KINDS }
  validates :status, inclusion: { in: STATUSES }
  validates :provider_message_id, uniqueness: true, allow_nil: true

  scope :pending, -> { where(status: "pending") }

  def pending?
    status == "pending"
  end
end
