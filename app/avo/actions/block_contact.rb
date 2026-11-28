class Avo::Actions::BlockContact < Avo::BaseAction
  self.name = "Bloquer le numéro"
  self.message = "Ses prochains SMS seront ignorés et sa conversation disparaîtra des listes de l’équipe."

  def handle(**args)
    args[:query].each { |contact| contact.block!(by: current_user) unless contact.blocked? }
    succeed "#{args[:query].count} numéro(s) bloqué(s)."
  end
end
