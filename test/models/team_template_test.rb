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
require "test_helper"

class TeamTemplateTest < ActiveSupport::TestCase
  PLACE = "au Pimms Médiation, 663 rue Neper à Nîmes".freeze

  setup do
    @team = create(:team, places: [ PLACE, "par téléphone" ])
    create(:user, name: "Camille Durand", teams: [ @team ])
    @template = create(:team_template, team: @team)
    @now = Time.zone.local(2026, 11, 30, 9, 0)
  end

  def fill(template = @template, **values)
    template.fill({ "date" => "2026-12-01", "heure" => "14:30", "conseiller" => "Camille", "lieu" => PLACE }.merge(values.transform_keys(&:to_s)), now: @now)
  end

  test "renders the reminder in words, exactly as Meta's template words it" do
    filled = fill

    assert filled.valid?, filled.errors.inspect
    assert_equal "Pimms Médiation Nîmes : vous avez rendez-vous mardi 1er décembre à 14 h 30 avec Camille, " \
      "au Pimms Médiation, 663 rue Neper à Nîmes. Si vous ne pouvez pas venir, prévenez-nous en répondant à ce message.", filled.content
    assert_equal({ "date" => "mardi 1er décembre", "heure" => "14 h 30", "conseiller" => "Camille", "lieu" => PLACE }, filled.words)
    assert_equal Time.zone.local(2026, 12, 1, 14, 30), filled.event_at
    assert_equal "Europe/Paris", filled.event_at.time_zone.tzinfo.name
  end

  test "dates and times read as people say them" do
    assert_equal "jeudi 3 décembre", TeamTemplate.date_in_words(Date.new(2026, 12, 3), today: @now.to_date)
    assert_equal "vendredi 1er janvier 2027", TeamTemplate.date_in_words(Date.new(2027, 1, 1), today: @now.to_date)
    assert_equal "9 h", TeamTemplate.time_in_words(9, 0)
    assert_equal "9 h 05", TeamTemplate.time_in_words(9, 5)
  end

  test "says what is missing or wrong, and never renders a reminder for a past appointment" do
    assert_includes fill(date: "").errors, "Indiquez la date."
    assert_includes fill(heure: "25:00").errors, "L’heure n’est pas valide."
    assert_includes fill(conseiller: "Mallory").errors, "Choisissez le conseiller dans la liste."
    assert_includes fill(lieu: "chez moi").errors, "Choisissez le lieu dans la liste."
    assert_includes fill(date: "2026-11-30", heure: "08:59").errors, "Ce rendez-vous est déjà passé : vérifiez la date et l’heure."
    assert_includes fill(date: "pas une date").errors, "La date n’est pas valide."
    assert fill(date: "").content.start_with?("Pimms Médiation Nîmes : vous avez rendez-vous … à 14 h 30 avec")
  end

  test "a workshop: its start bounds the reminder, and it ends after it starts" do
    workshop = create(:workshop_team_template, team: @team)
    values = { activite: "  l’atelier   numérique ", date: "2026-12-03", debut: "09:30", fin: "11:30", lieu: PLACE }
    filled = workshop.fill(values, now: @now)

    assert filled.valid?, filled.errors.inspect
    assert_equal "Pimms Médiation Nîmes : nous vous attendons pour l’atelier numérique, le jeudi 3 décembre, de 9 h 30 à 11 h 30, " \
      "au Pimms Médiation, 663 rue Neper à Nîmes. Si vous ne pouvez pas venir, prévenez-nous en répondant à ce message.", filled.content
    assert_equal Time.zone.local(2026, 12, 3, 9, 30), filled.event_at
    assert_includes workshop.fill(values.merge(fin: "09:00"), now: @now).errors, "L’heure de fin doit venir après l’heure de début."
    assert_includes workshop.fill(values.merge(activite: "x" * 61), now: @now).errors, "« Activité » ne doit pas dépasser 60 caractères."
  end

  test "a workshop invitation: worded as Meta's `invitation_atelier`, « Je m’inscris » or « Pas cette fois »" do
    invitation = create(:invitation_team_template, team: @team)
    filled = invitation.fill({ atelier: "« Premiers pas sur internet »", date: "2026-12-03", debut: "14:00", fin: "16:00", lieu: PLACE }, now: @now)

    assert filled.valid?, filled.errors.inspect
    assert_equal "Pimms Médiation Nîmes : dans le cadre de votre accompagnement, votre conseiller vous propose l’atelier " \
      "« Premiers pas sur internet », le jeudi 3 décembre de 14 h à 16 h, au Pimms Médiation, 663 rue Neper à Nîmes. Gratuit.", filled.content
    assert_equal Time.zone.local(2026, 12, 3, 14, 0), filled.event_at
    assert_equal %w[accept decline], invitation.reply_buttons.map { |button| button["id"] }
    assert_equal "accept", invitation.button_id_for("Je m’inscris")
    assert invitation.reminder?, "its workshop bounds how long it may wait on WhatsApp, as a reminder's appointment"
  end

  test "buttons keep stable ids, fit a free WhatsApp message, and a tap is read by id or by its words" do
    assert_equal %w[confirm decline], @template.reply_buttons.map { |button| button["id"] }
    assert_equal "confirm", @template.button_id_for("Je confirme")
    assert_equal "decline", @template.button_id_for("decline")
    assert_nil @template.button_id_for("Appeler le Pimms"), "the call button is not a reply"

    too_long = build(:team_template, team: @team, key: "x", buttons: [ { "id" => "a", "title" => "Je ne pourrai pas venir" } ])
    assert_not too_long.valid?
    four = build(:team_template, team: @team, key: "y", buttons: %w[a b c d].map { |id| { "id" => id, "title" => id } })
    assert_not four.valid?
    assert_not build(:team_template, team: @team, key: "z", body: "{{inconnu}}").valid?
  end

  test "installs the two reminders and the workshop invitation once per team" do
    team = create(:team)
    2.times { TeamTemplate.install_standard!(team) }

    assert_equal [ "Rappel de rendez-vous", "Rappel d’atelier", "Invitation à un atelier" ], team.team_templates.map(&:title)
    assert team.team_templates.all?(&:valid?)
    assert team.team_templates.all?(&:reminder?)
  end

  test "a team's places are phrases, cleaned up" do
    @team.update!(places: [ "  par   téléphone ", "", "par téléphone" ])

    assert_equal [ "par téléphone" ], @team.reload.places
    assert_equal [ "Camille" ], @team.member_first_names
  end
end
