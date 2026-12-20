# Where an inbound SMS goes, from its sender and the line it arrived on:
#
# - a named sender a super admin added to a team (« ImmerFacile »): its
#   contact, chosen among teams the way known numbers are;
# - any other sender that is not a person (an alphanumeric sender, a short
#   number such as 2050): to super admins by email, never into a conversation;
# - a known number: its contact. When several teams know it, the team that
#   sends through this line, then the line's reception team, then the
#   oldest contact; archived teams do not count;
# - a blocked contact: nowhere, the SMS is ignored;
# - an unknown number: a new, unnamed contact in the line's reception team,
#   to be named from its "Expéditeurs inconnus" list;
# - an unknown number on a line without a reception team: to super admins.
class InboundRouting
  Route = Struct.new(:outcome, :contact, keyword_init: true)

  attr_reader :phone_line, :sender

  def initialize(from:, to: nil, phone_line: nil)
    @raw_sender = from.to_s
    @sender = PhonyRails.normalize_number(@raw_sender)
    @phone_line = phone_line || line_for(to)
  end

  # outcome: :contact (a known, unblocked contact), :new_contact (unsaved,
  # unnamed, in the reception team), :blocked, :not_a_person or :no_team.
  def route
    contact = person? ? known_contact : named_sender
    return Route.new(outcome: contact.blocked? ? :blocked : :contact, contact:) if contact
    return Route.new(outcome: :not_a_person) unless person?

    team = phone_line&.inbound_team
    return Route.new(outcome: :no_team) if team.nil? || team.archived?

    Route.new(outcome: :new_contact, contact: team.contacts.build(phone: sender, origin: :inbound))
  end

  def person?
    self.class.person?(@raw_sender)
  end

  # Whether a sender looks like a person's phone number, rather than a name
  # (« ImmerFacile ») or a short number (2050).
  def self.person?(sender)
    sender.to_s.match?(/\A\+?[\d\s.()-]+\z/) && PhonyRails.plausible_number?(sender.to_s)
  end

  private

  def line_for(number)
    PhoneLine.find_by(phone: PhonyRails.normalize_number(number.to_s)) if number.present?
  end

  def known_contact
    best_of(Contact.where(phone: sender))
  end

  def named_sender
    best_of(Contact.named_sender(@raw_sender)) if @raw_sender.present?
  end

  # A sender blocked by one team still reaches another team that knows it:
  # it is blocked only when every team that knows it blocked it.
  def best_of(scope)
    contacts = scope.includes(:team).reject { |contact| contact.team.archived? }
    (contacts.reject(&:blocked?).presence || contacts)
      .min_by { |contact| [ sends_through_line?(contact.team) ? 0 : 1, reception_team?(contact.team) ? 0 : 1, contact.created_at ] }
  end

  def sends_through_line?(team)
    return false unless phone_line

    team.phone_line_id == phone_line.id || (team.phone_line_id.nil? && phone_line.default?)
  end

  def reception_team?(team)
    phone_line&.inbound_team_id == team.id
  end
end
