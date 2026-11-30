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
  end
end
