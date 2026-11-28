class Avo::Actions::ArchiveTeam < Avo::BaseAction
  self.name = "Archiver l’équipe"
  self.message = "Ses membres ne pourront plus l’ouvrir ni envoyer de messages. Rien n’est supprimé : l’équipe peut être désarchivée."

  def handle(**args)
    args[:query].each(&:archive!)
    succeed "#{args[:query].count} équipe(s) archivée(s)."
  end
end
