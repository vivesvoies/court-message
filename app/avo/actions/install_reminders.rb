# Gives a team the two reminder modèles and the workshop invitation, as
# their Meta templates word them (TeamTemplate::STANDARD). Those it already has are left as they are.
class Avo::Actions::InstallReminders < Avo::BaseAction
  self.name = "Installer les rappels"
  self.message = "L’équipe reçoit « Rappel de rendez-vous », « Rappel d’atelier » et « Invitation à un atelier », " \
    "au nom de Pimms Médiation Nîmes. Ajoutez aussi ses lieux, sur l’équipe."

  def handle(**args)
    args[:query].each { |team| TeamTemplate.install_standard!(team) }
    succeed "Rappels installés pour #{args[:query].count} équipe(s)."
  end
end
