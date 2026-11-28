class Avo::Actions::UnblockContact < Avo::BaseAction
  self.name = "Débloquer le numéro"
  self.message = "Ses SMS arriveront de nouveau dans sa conversation."

  def handle(**args)
    args[:query].each(&:unblock!)
    succeed "#{args[:query].count} numéro(s) débloqué(s)."
  end
end
