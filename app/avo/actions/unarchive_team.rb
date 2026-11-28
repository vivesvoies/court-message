class Avo::Actions::UnarchiveTeam < Avo::BaseAction
  self.name = "Désarchiver l’équipe"
  self.message = "Ses membres pourront de nouveau l’ouvrir et envoyer des messages."

  def handle(**args)
    args[:query].each(&:unarchive!)
    succeed "#{args[:query].count} équipe(s) désarchivée(s)."
  end
end
