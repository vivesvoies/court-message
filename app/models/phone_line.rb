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
# A line can name a fallback line (typically Vonage): new sends are routed
# there while the line is inactive, and MessageFallbackService re-routes
# stuck or modem-failed messages there (automatically when
# fallback_after_minutes is set, or after an admin deactivates the line).
class PhoneLine < ApplicationRecord
  PROVIDERS = %w[vonage sms_gateway].freeze

  # A modem report older than this is treated as unknown/unhealthy.
  MODEM_CHECK_TIMEOUT = 15.minutes
  # Routing stops trusting a modem report sooner. A dead modem is reported
  # right away (modem_ok false); this only catches a daemon that keeps
  # polling but stopped reporting, without flapping during a long batch of
  # sends between two heartbeats.
  MODEM_REPORT_WITHIN = 5.minutes

  belongs_to :sms_gateway, optional: true
  # Where SMS from numbers no team knows go (see InboundRouting).
  belongs_to :inbound_team, class_name: "Team", optional: true
  belongs_to :fallback_phone_line, class_name: "PhoneLine", optional: true
  # Lines relying on this one as their fallback: point them elsewhere first.
  has_many :fallback_for_lines, class_name: "PhoneLine", foreign_key: :fallback_phone_line_id,
    inverse_of: :fallback_phone_line, dependent: :restrict_with_error
  has_many :teams, dependent: :nullify
  has_many :messages, dependent: :nullify
  has_many :whatsapp_spends, dependent: :delete_all

  phony_normalize :phone
  validates :phone, presence: true, uniqueness: true, phony_plausible: true
  validates :provider, inclusion: { in: PROVIDERS }
  validates :sms_gateway, presence: true, if: :sms_gateway_provider?
  # Backed by a partial unique index for race safety.
  validates :default, uniqueness: true, if: :default?
  validates :fallback_after_minutes, numericality: { greater_than: 0, allow_nil: true }
  validate :fallback_is_not_self
  # Meta's id for the number on WhatsApp: a webhook names its line by it.
  # Backed by a partial unique index.
  validates :whatsapp_phone_number_id, uniqueness: true, allow_nil: true
  normalizes :whatsapp_phone_number_id, :whatsapp_business_account_id, with: ->(id) { id.to_s.strip.presence }

  scope :active, -> { where(active: true) }

  # The line a WhatsApp webhook is about. An id we don't know is no line:
  # such a webhook is refused, never routed to a guess.
  def self.for_whatsapp(phone_number_id)
    find_by(whatsapp_phone_number_id: phone_number_id) if phone_number_id.present?
  end

  def whatsapp?
    whatsapp_phone_number_id.present?
  end

  # Whether messages may leave on WhatsApp from this line now: it has a
  # WhatsApp number, is active, and Meta did not turn us down for the whole
  # line (see pause_whatsapp!).
  def whatsapp_usable?
    whatsapp? && active? && whatsapp_paused_at.nil?
  end

  # The line a team's WhatsApp messages leave from: the team's own line or
  # the default one, as for SMS, but never a fallback line: WhatsApp needs
  # no gateway, and its number is the line's own.
  def self.whatsapp_line_for(team)
    line = with_whatsapp_for(team)
    line if line&.whatsapp_usable?
  end

  # The same line whether or not it may send now: a contact's « Canal
  # privilégié » and what is known about the person hold through a pause.
  def self.with_whatsapp_for(team)
    line = team&.phone_line || default_line
    line if line&.whatsapp?
  end

  # Meta refused a send for a reason that holds for the whole line (token,
  # account, payment): WhatsApp stops on the line, messages go by SMS, until
  # a super admin resumes it in Avo (ResumeWhatsapp). Returns true only for
  # the call that paused it, so super admins are told once.
  def pause_whatsapp!(reason, at: Time.current)
    PhoneLine.where(id:, whatsapp_paused_at: nil)
      .update_all(whatsapp_paused_at: at, whatsapp_paused_reason: reason.to_s.truncate(250), updated_at: at) == 1
  end

  def self.default_line
    find_by(default: true)
  end

  # The sender number used before phone lines existed, kept as a last-resort
  # fallback so the app works with no PhoneLine rows at all.
  def self.legacy_number
    case Rails.env.to_sym
    when :staging
      "33644639777"
    when :production
      "33644635900"
    else
      "33644630057"
    end
  end

  # The line an outbound message for this team should use: the team's line,
  # or the default line. When that line is deactivated or currently
  # unreachable (gateway offline, modem down), its fallback line (one hop)
  # if that one is usable. An active line with no usable fallback keeps its
  # messages queued until it recovers; a deactivated one hands over to the
  # default line. May return nil (callers fall back to legacy_number over
  # Vonage).
  def self.route_for(team)
    preferred = team&.phone_line || default_line
    return preferred if preferred.nil? || preferred.usable?

    fallback = preferred.fallback_phone_line
    return fallback if fallback&.usable?
    return preferred if preferred.active?

    default = default_line
    default&.active? ? default : nil
  end

  def usable?
    active? && reachable?
  end

  # Whether a message sent now can be expected to leave promptly. Vonage is
  # assumed reachable; a gateway line needs its gateway polling and its modem
  # reporting healthy (registered on the network) recently.
  def reachable?
    return true unless sms_gateway_provider?

    sms_gateway.present? && sms_gateway.online? && modem_ok == true &&
      last_modem_check_at.present? && last_modem_check_at > MODEM_REPORT_WITHIN.ago
  end

  def vonage_provider?
    provider == "vonage"
  end

  def sms_gateway_provider?
    provider == "sms_gateway"
  end

  def formatted_phone
    phone.phony_formatted(format: :national)
  end

  # Daily loopback test of a SIM gateway line (when loopback_enabled): the
  # app asks the gateway, through its heartbeat, to text its own number with
  # a single-use code; the gateway reports it when it comes back. The whole
  # chain is then known to work: app, gateway, modem, network, and back.
  LOOPBACK_EVERY = 1.day
  # Asked for during office hours (Paris), after the morning reminders, so
  # that someone can act on a failure the same day.
  LOOPBACK_HOURS = 10...17
  # An SMS to oneself comes back within seconds; past this, it is lost.
  LOOPBACK_ANSWER_WITHIN = 1.hour

  def loopback_due?(now = Time.current)
    loopback_enabled? && LOOPBACK_HOURS.cover?(now.hour) &&
      (loopback_requested_at.nil? || loopback_requested_at <= now - LOOPBACK_EVERY)
  end

  # A new code, which replaces any previous one: only the latest test counts.
  def request_loopback!(now = Time.current)
    code = SecureRandom.alphanumeric(10)
    update_columns(loopback_code: code, loopback_requested_at: now)
    code
  end

  # True when the code is the one asked for, which it then uses up.
  def confirm_loopback!(code, now = Time.current)
    return false if loopback_code.blank? || code.blank?
    return false unless ActiveSupport::SecurityUtils.secure_compare(loopback_code, code.to_s)

    update_columns(loopback_code: nil, loopback_confirmed_at: now)
    true
  end

  # Asked for long enough ago, and still not back.
  def loopback_overdue?(now = Time.current)
    loopback_enabled? && loopback_requested_at.present? && loopback_requested_at < now - LOOPBACK_ANSWER_WITHIN &&
      (loopback_confirmed_at.nil? || loopback_confirmed_at < loopback_requested_at)
  end

  def record_modem_check!(ok:, details: nil)
    update_columns(modem_ok: ok, modem_details: details, last_modem_check_at: Time.current)
  end

  def modem_check_stale?
    last_modem_check_at.nil? || last_modem_check_at < MODEM_CHECK_TIMEOUT.ago
  end

  private

  def fallback_is_not_self
    errors.add(:fallback_phone_line, :invalid) if fallback_phone_line_id.present? && fallback_phone_line_id == id
  end
end
