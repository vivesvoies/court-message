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
require "test_helper"

class MessageAttemptTest < ActiveSupport::TestCase
  test "carries our own reference from the start" do
    attempt = build(:message_attempt)
    reference = attempt.reference

    attempt.save!
    assert_match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/, reference)
    assert_equal(reference, attempt.reload.reference)
    assert(attempt.pending?)
  end

  # The lock against sending twice: a message whose send is in flight, or
  # whose answer was lost, cannot get a second attempt.
  test "a message has at most one pending attempt" do
    message = create(:outbound_message, channel: :whatsapp)
    create(:message_attempt, message:)

    assert_raises(ActiveRecord::RecordNotUnique) { create(:message_attempt, message:) }
  end

  test "a settled attempt leaves room for the next" do
    message = create(:outbound_message, channel: :whatsapp)
    create(:message_attempt, message:, status: "refused")
    create(:message_attempt, message:, status: "delivered", provider_message_id: "wamid.A")

    assert_equal(1, create(:message_attempt, message:).message.attempts.pending.count)
  end

  test "one attempt per provider id, so a status lands once" do
    create(:message_attempt, status: "accepted", provider_message_id: "wamid.A")

    assert_not(build(:message_attempt, status: "accepted", provider_message_id: "wamid.A").valid?)
    assert_raises(ActiveRecord::RecordNotUnique) do
      build(:message_attempt, status: "accepted", provider_message_id: "wamid.A").save(validate: false)
    end
  end

  test "knows its channels, kinds and statuses" do
    assert_not(build(:message_attempt, channel: "fax").valid?)
    assert_not(build(:message_attempt, kind: "poll").valid?)
    assert_not(build(:message_attempt, status: "lost").valid?)
  end

  test "goes with its message" do
    attempt = create(:message_attempt)

    attempt.message.destroy!

    assert_not(MessageAttempt.exists?(attempt.id))
  end
end
