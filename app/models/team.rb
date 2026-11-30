# == Schema Information
#
# Table name: teams
#
#  id              :bigint           not null, primary key
#  address         :text
#  archived_at     :datetime
#  default_channel :string           default("sms"), not null
#  desc            :text
#  name            :text             not null
#  places          :jsonb            not null
#  slug            :text             not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  phone_line_id   :bigint
#
# Indexes
#
#  index_teams_on_name           (name) UNIQUE
#  index_teams_on_phone_line_id  (phone_line_id)
#  index_teams_on_slug           (slug) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (phone_line_id => phone_lines.id)
#

class Team < ApplicationRecord
  # The ways a team can write to a person, in the order the forms offer them.
  CHANNELS = %w[whatsapp sms].freeze

  belongs_to :phone_line, optional: true
  has_many :memberships, dependent: :destroy
  has_many :users, through: :memberships
  has_many :contacts
  has_many :conversations, through: :contacts
  # Its modèles with fields (the reminders), see TeamTemplate.
  has_many :team_templates, -> { ordered }, dependent: :destroy, inverse_of: :team
  delegate :include?, to: :users

  # An archived team stays in the database with its history, but its
  # members can no longer open it or send anything from it (see Ability and
  # ApplicationController#reject_archived_team).
  scope :active, -> { where(archived_at: nil) }
  scope :archived, -> { where.not(archived_at: nil) }

  before_validation :set_slug, if: -> { slug.blank? }
  validates :name, uniqueness: true, presence: true
  validates :slug, uniqueness: true, presence: true
  # « Canal par défaut »: where the team starts with a person who has no
  # « Canal privilégié » of their own (Contact#channel).
  validates :default_channel, inclusion: { in: CHANNELS }
  # The places its reminders may name, as they read in the sentence (« au
  # Pimms Médiation, 663 rue Neper à Nîmes », « par téléphone »).
  validate :places_are_phrases
  normalizes :places, with: ->(places) { Array(places).map { |place| place.to_s.squish }.compact_blank.uniq }

  def to_param
    slug
  end

  # The sender number this team's outbound messages currently use.
  def outbound_number
    PhoneLine.route_for(self)&.phone || PhoneLine.legacy_number
  end

  def archived?
    archived_at.present?
  end

  def archive!
    update!(archived_at: Time.current) unless archived?
  end

  def unarchive!
    update!(archived_at: nil)
  end

  # Conversations waiting in the team's "Expéditeurs inconnus" list.
  def unknown_senders_count
    contacts.unidentified.not_blocked.count
  end

  def self.unknown_senders_count_stream(team) = "team_unknown_senders_count_#{team.id}"

  # The count on the "Expéditeurs inconnus" tab, followed whatever tab is open.
  def broadcast_unknown_senders_count
    Turbo::StreamsChannel.broadcast_replace_to(
      self.class.unknown_senders_count_stream(self),
      target: "unknown_senders_count_#{id}",
      partial: "conversations/unknown_senders_count", locals: { team: self, count: unknown_senders_count }
    )
  end

  # Who a reminder may name as « conseiller »: the members' first names.
  def member_first_names
    users.filter_map { |user| user.name.to_s.split.first }.uniq.sort
  end

  # Sugar for CanCanCan
  def team = self

  private

  def places_are_phrases
    return if places.is_a?(Array) && places.all? { |place| place.is_a?(String) && place.length <= 120 }

    errors.add(:places, "doivent être des phrases de 120 caractères au plus")
  end

  def set_slug
    self.slug = name.parameterize if name
  end
end
