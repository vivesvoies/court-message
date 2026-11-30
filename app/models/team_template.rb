# A team's modèle with fields: « Rappel de rendez-vous », « Rappel
# d’atelier ». Not to be confused with Template, an agent's own saved texts
# (unchanged), nor with WhatsappTemplate, Meta's approved wording.
#
# - `body` is the one wording for both channels, with named fields
#   (« {{date}} »). It is the text Meta approved, word for word: the SMS,
#   the WhatsApp message and the composer's preview are the same.
# - `fields` say what the agent fills and how: a real date (rendered
#   « mardi 1er décembre »), a time (« 14 h 30 »), a team member's first
#   name, one of the team's places, or a short text. The field marked
#   `starts` is the appointment's time, with the date: it bounds how long
#   the reminder may wait on WhatsApp.
# - `buttons` have stable ids (`confirm`, `decline`, `call`): a tap keeps
#   the id, never only the words. A `phone` button is only in the Meta
#   template; a free message inside the window carries the reply buttons.
# - `key` names the modèle across teams. A WhatsApp template backs it on a
#   line's account when its `template_key` is this key
#   (WhatsappTemplate.usable_for); without one the modèle still works by
#   SMS and inside the window.
# == Schema Information
#
# Table name: team_templates
#
#  id         :bigint           not null, primary key
#  body       :text             not null
#  buttons    :jsonb            not null
#  fields     :jsonb            not null
#  key        :string           not null
#  position   :integer          default(0), not null
#  title      :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  team_id    :bigint           not null
#
# Indexes
#
#  index_team_templates_on_team_id_and_key  (team_id,key) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (team_id => teams.id)
#
class TeamTemplate < ApplicationRecord
  FIELD_TYPES = %w[date time member place text].freeze
  # Meta's limit for a quick reply in a free message (25 in a template).
  BUTTON_TITLE_MAX = 20
  # A free interactive message carries at most 3 reply buttons.
  REPLY_BUTTONS_MAX = 3
  # A short text field (an activity): Meta refuses line breaks, tabs and
  # runs of spaces in a parameter.
  TEXT_MAX = 60
  LANGUAGE = "fr".freeze

  DAYS = %w[dimanche lundi mardi mercredi jeudi vendredi samedi].freeze
  MONTHS = %w[janvier février mars avril mai juin juillet août septembre octobre novembre décembre].freeze

  # The two reminders and the workshop invitation, as their Meta templates
  # (`rappel_rdv`, `rappel_atelier`, `invitation_atelier`) word them.
  # Installed per team (install_standard!): the organisation's name is in
  # the wording. The invitation goes as its template only if Meta approved
  # it as utility, as any other; otherwise by SMS. One person at a time:
  # no batch.
  STANDARD = [
    { key: "rappel_rdv", title: "Rappel de rendez-vous", position: 1,
      body: "Pimms Médiation Nîmes : vous avez rendez-vous {{date}} à {{heure}} avec {{conseiller}}, {{lieu}}. " \
            "Si vous ne pouvez pas venir, prévenez-nous en répondant à ce message.",
      fields: [
        { "name" => "date", "label" => "Date", "type" => "date" },
        { "name" => "heure", "label" => "Heure", "type" => "time", "starts" => true },
        { "name" => "conseiller", "label" => "Conseiller", "type" => "member" },
        { "name" => "lieu", "label" => "Lieu", "type" => "place" }
      ],
      buttons: [
        { "id" => "confirm", "title" => "Je confirme" },
        { "id" => "decline", "title" => "Je ne pourrai pas" },
        { "id" => "call", "title" => "Appeler le Pimms", "type" => "phone" }
      ] },
    { key: "rappel_atelier", title: "Rappel d’atelier", position: 2,
      body: "Pimms Médiation Nîmes : nous vous attendons pour {{activite}}, le {{date}}, de {{debut}} à {{fin}}, {{lieu}}. " \
            "Si vous ne pouvez pas venir, prévenez-nous en répondant à ce message.",
      fields: [
        { "name" => "activite", "label" => "Activité", "type" => "text", "placeholder" => "l’atelier numérique" },
        { "name" => "date", "label" => "Date", "type" => "date" },
        { "name" => "debut", "label" => "Début", "type" => "time", "starts" => true },
        { "name" => "fin", "label" => "Fin", "type" => "time", "after" => "debut" },
        { "name" => "lieu", "label" => "Lieu", "type" => "place" }
      ],
      buttons: [
        { "id" => "confirm", "title" => "Je viens" },
        { "id" => "decline", "title" => "Je ne pourrai pas" },
        { "id" => "call", "title" => "Appeler le Pimms", "type" => "phone" }
      ] },
    { key: "invitation_atelier", title: "Invitation à un atelier", position: 3,
      body: "Pimms Médiation Nîmes : dans le cadre de votre accompagnement, votre conseiller vous propose l’atelier {{atelier}}, " \
            "le {{date}} de {{debut}} à {{fin}}, {{lieu}}. Gratuit.",
      fields: [
        { "name" => "atelier", "label" => "Atelier", "type" => "text", "placeholder" => "« Premiers pas sur internet »" },
        { "name" => "date", "label" => "Date", "type" => "date" },
        { "name" => "debut", "label" => "Début", "type" => "time", "starts" => true },
        { "name" => "fin", "label" => "Fin", "type" => "time", "after" => "debut" },
        { "name" => "lieu", "label" => "Lieu", "type" => "place" }
      ],
      buttons: [
        { "id" => "accept", "title" => "Je m’inscris" },
        { "id" => "decline", "title" => "Pas cette fois" }
      ] }
  ].freeze

  # What an agent filled in: the words each field puts in the text (kept
  # on the message as `fields`, sent to Meta as named parameters), the
  # appointment's start, the text, and what is missing or wrong, in French.
  Filled = Struct.new(:words, :event_at, :content, :errors, keyword_init: true) do
    def valid? = errors.empty?
  end

  belongs_to :team
  # A modèle messages were written from stays: they point at it.
  has_many :messages, dependent: :restrict_with_error

  validates :key, presence: true, uniqueness: { scope: :team_id }, format: { with: /\A[a-z0-9_]+\z/ }
  validates :title, :body, presence: true
  validate :fields_are_well_formed
  validate :buttons_are_well_formed

  scope :ordered, -> { order(:position, :id) }

  def self.install_standard!(team)
    STANDARD.map do |attributes|
      team.team_templates.find_or_create_by!(key: attributes[:key]) { |template| template.assign_attributes(attributes.except(:key)) }
    end
  end

  # « 14 h 30 », « 9 h ».
  def self.time_in_words(hour, minute)
    minute.zero? ? "#{hour} h" : "#{hour} h #{minute.to_s.rjust(2, '0')}"
  end

  # « mardi 1er décembre », with the year when it is not `today`'s.
  def self.date_in_words(date, today: Time.zone.today)
    day = date.day == 1 ? "1er" : date.day.to_s
    words = "#{DAYS[date.wday]} #{day} #{MONTHS[date.month - 1]}"
    date.year == today.year ? words : "#{words} #{date.year}"
  end

  # The fields' names, in the order the wording uses them.
  def field_names = fields.map { |field| field["name"] }

  # A short line under the title in the picker: « Date, heure, conseiller, lieu ».
  def summary = fields.map { |field| field["label"] }.join(", ").downcase.upcase_first

  # The buttons a person taps to answer: in a free message, and to tell a
  # tap's id from its words.
  def reply_buttons = buttons.reject { |button| button["type"] == "phone" }

  # A tap's button, from what WhatsApp sends back: our id (a free
  # message's reply), or the button's words (a template's quick reply).
  def button_id_for(*words)
    words.map(&:to_s).compact_blank.each do |word|
      button = reply_buttons.find { |candidate| candidate["id"] == word } || reply_buttons.find { |candidate| candidate["title"] == word }
      return button["id"] if button
    end
    nil
  end

  # A reminder has an appointment: a date and the time it starts.
  def reminder?
    fields.any? { |field| field["type"] == "date" } && fields.any? { |field| field["starts"] }
  end

  # The text with these words in it, or « … » where one is missing.
  def render(words)
    body.gsub(/\{\{(\w+)\}\}/) { words[Regexp.last_match(1)].presence || "…" }
  end

  # The agent's values (`raw`: date "2026-12-01", time "14:30", names)
  # checked and put into words. `now` refuses an appointment already past.
  def fill(raw, now: Time.current)
    raw = (raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h).transform_keys(&:to_s)
    errors = []
    words = {}
    times = {}
    date = nil

    fields.each do |field|
      name = field["name"]
      value = raw[name].to_s.strip
      if value.empty?
        errors << "Indiquez #{field_noun(field)}."
        next
      end

      case field["type"]
      when "date"
        date = parse_date(value)
        next errors << "La date n’est pas valide." unless date

        words[name] = self.class.date_in_words(date, today: now.in_time_zone.to_date)
      when "time"
        match = value.match(/\A(\d{1,2}):(\d{2})\z/)
        hour, minute = match && [ match[1].to_i, match[2].to_i ]
        next errors << "#{time_noun(field).upcase_first} n’est pas valide." unless hour && hour < 24 && minute < 60

        times[name] = hour * 60 + minute
        words[name] = self.class.time_in_words(hour, minute)
      when "member"
        next errors << "Choisissez le conseiller dans la liste." unless team.member_first_names.include?(value)

        words[name] = value
      when "place"
        next errors << "Choisissez le lieu dans la liste." unless team.places.include?(value)

        words[name] = value
      when "text"
        value = value.squish
        next errors << "« #{field['label']} » ne doit pas dépasser #{TEXT_MAX} caractères." if value.length > TEXT_MAX

        words[name] = value
      end
    end

    fields.each do |field|
      after = field["after"]
      next unless after && times[field["name"]] && times[after]
      next if times[field["name"]] > times[after]

      errors << "L’heure de fin doit venir après l’heure de début."
    end

    event_at = start_time(date, times)
    errors << "Ce rendez-vous est déjà passé : vérifiez la date et l’heure." if event_at && event_at <= now

    Filled.new(words:, event_at:, content: render(words), errors: errors.uniq)
  end

  private

  def parse_date(value)
    Date.iso8601(value)
  rescue Date::Error
    nil
  end

  def start_time(date, times)
    starts = fields.find { |field| field["starts"] }
    minutes = starts && times[starts["name"]]
    return nil unless date && minutes

    Time.zone.local(date.year, date.month, date.day, minutes / 60, minutes % 60)
  end

  def field_noun(field)
    case field["type"]
    when "date" then "la date"
    when "time" then time_noun(field)
    when "member" then "le conseiller"
    when "place" then "le lieu"
    else "« #{field['label']} »"
    end
  end

  # « l’heure », or « l’heure de début » for a field labelled « Début ».
  def time_noun(field)
    label = field["label"].to_s.downcase
    label == "heure" ? "l’heure" : "l’heure de #{label}"
  end

  def fields_are_well_formed
    unless fields.is_a?(Array) && fields.all? { |field| field.is_a?(Hash) && field["name"].to_s.match?(/\A[a-z_]+\z/) && FIELD_TYPES.include?(field["type"]) && field["label"].present? }
      return errors.add(:fields, "doivent avoir chacun un nom, un libellé et un type parmi #{FIELD_TYPES.join(', ')}")
    end

    errors.add(:fields, "ont des noms en double") if field_names.uniq.size != field_names.size
    used = body.to_s.scan(/\{\{(\w+)\}\}/).flatten
    errors.add(:body, "nomme des champs inconnus : #{(used - field_names).join(', ')}") if (used - field_names).any?
  end

  def buttons_are_well_formed
    unless buttons.is_a?(Array) && buttons.all? { |button| button.is_a?(Hash) && button["id"].present? && button["title"].present? }
      return errors.add(:buttons, "doivent avoir chacun un identifiant et un libellé")
    end

    errors.add(:buttons, "ont des identifiants en double") if buttons.map { |button| button["id"] }.uniq.size != buttons.size
    errors.add(:buttons, ": #{REPLY_BUTTONS_MAX} réponses au plus") if reply_buttons.size > REPLY_BUTTONS_MAX
    if reply_buttons.any? { |button| button["title"].length > BUTTON_TITLE_MAX }
      errors.add(:buttons, ": #{BUTTON_TITLE_MAX} caractères au plus par libellé")
    end
  end
end
