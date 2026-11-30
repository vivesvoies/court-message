# Where an inbound SMS goes, from its sender and the line it arrived on:
#
# - not a person (an alphanumeric sender, a short number such as 2050): to
#   super admins by email, never into a conversation;
# - a known number: its contact. When several teams know it, the team that
#   sends through this line, then the line's reception team, then the
#   oldest contact; archived teams do not count;
# - a blocked contact: nowhere, the SMS is ignored;
# - an unknown number: a new, unnamed contact in the line's reception team,
#   to be named from its "Expéditeurs inconnus" list;
# - an unknown number on a line without a reception team: to super admins.
#
# A WhatsApp message also names the person on WhatsApp (`whatsapp_recipient`):
# a contact already linked to them is theirs before any number is looked up,
# and a sender WhatsApp shows without a number (a username) is known that way
# only. Unknown and without a number, they get no contact (a contact needs
# one): :no_number, to super admins.
class InboundRouting
  Route = Struct.new(:outcome, :contact, keyword_init: true)

  attr_reader :phone_line, :sender

  def initialize(from:, to: nil, phone_line: nil, whatsapp_recipient: nil)
    @raw_sender = from.to_s
    @sender = PhonyRails.normalize_number(@raw_sender)
    @phone_line = phone_line || line_for(to)
    @whatsapp_recipient = whatsapp_recipient
  end

  # outcome: :contact (a known, unblocked contact), :new_contact (unsaved,
  # unnamed, in the reception team), :blocked, :not_a_person, :no_number or
  # :no_team.
  def route
    contact = known_contact
    return known(contact) if contact
    return Route.new(outcome: :no_number) if @whatsapp_recipient && sender.blank?

    # A sender with no number once normalized is nobody we can look up, and
    # nobody to create a contact for.
    return Route.new(outcome: :not_a_person) unless person? && sender.present?

    team = phone_line&.inbound_team
    return Route.new(outcome: :no_team) if team.nil? || team.archived?

    Route.new(outcome: :new_contact, contact: team.contacts.build(phone: sender, origin: :inbound))
  end

  def person?
    @raw_sender.match?(/\A\+?[\d\s.()-]+\z/) && PhonyRails.plausible_number?(@raw_sender)
  end

  private

  def line_for(number)
    PhoneLine.find_by(phone: PhonyRails.normalize_number(number.to_s)) if number.present?
  end

  def known(contact)
    Route.new(outcome: contact.blocked? ? :blocked : :contact, contact:)
  end

  # By the WhatsApp person first, then by number. A number blocked by one
  # team still reaches another team that knows it: it is blocked only when
  # every team that knows it blocked it.
  def known_contact
    scopes = []
    scopes << Contact.where(whatsapp_recipient_id: @whatsapp_recipient.id) if @whatsapp_recipient&.persisted?
    scopes << Contact.with_phone(sender) if person? && sender.present?
    return nil if scopes.empty?

    contacts = scopes.reduce(:or).includes(:team).reject { |contact| contact.team.archived? }
    (contacts.reject(&:blocked?).presence || contacts).min_by do |contact|
      [ whatsapp_linked?(contact) ? 0 : 1, sends_through_line?(contact.team) ? 0 : 1,
        reception_team?(contact.team) ? 0 : 1, contact.created_at ]
    end
  end

  def whatsapp_linked?(contact)
    @whatsapp_recipient.present? && contact.whatsapp_recipient_id == @whatsapp_recipient.id
  end

  def sends_through_line?(team)
    return false unless phone_line

    team.phone_line_id == phone_line.id || (team.phone_line_id.nil? && phone_line.default?)
  end

  def reception_team?(team)
    phone_line&.inbound_team_id == team.id
  end
end
