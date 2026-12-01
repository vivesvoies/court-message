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
FactoryBot.define do
  factory :team_template do
    team
    key { "rappel_rdv" }
    title { "Rappel de rendez-vous" }
    body { TeamTemplate::STANDARD.first[:body] }
    fields { TeamTemplate::STANDARD.first[:fields] }
    buttons { TeamTemplate::STANDARD.first[:buttons] }

    factory :workshop_team_template do
      key { "rappel_atelier" }
      title { "Rappel d’atelier" }
      body { TeamTemplate::STANDARD.second[:body] }
      fields { TeamTemplate::STANDARD.second[:fields] }
      buttons { TeamTemplate::STANDARD.second[:buttons] }
    end

    factory :invitation_team_template do
      key { "invitation_atelier" }
      title { "Invitation à un atelier" }
      body { TeamTemplate::STANDARD.third[:body] }
      fields { TeamTemplate::STANDARD.third[:fields] }
      buttons { TeamTemplate::STANDARD.third[:buttons] }
    end
  end
end
