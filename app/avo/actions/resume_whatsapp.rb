class Avo::Actions::ResumeWhatsapp < Avo::BaseAction
  self.name = "Relancer WhatsApp sur la ligne"
  self.message = "À faire seulement une fois réglé chez Meta ce qui a arrêté WhatsApp (jeton, compte, paiement) : sinon le prochain envoi l’arrête de nouveau. Les messages repartent sur WhatsApp quand la personne a écrit depuis moins de 24 heures."

  def handle(**args)
    args[:query].each do |line|
      if line.whatsapp_paused_at.nil?
        error "#{line.phone} : WhatsApp n’était pas arrêté."
        next
      end

      line.update!(whatsapp_paused_at: nil, whatsapp_paused_reason: nil)
      succeed "#{line.phone} : WhatsApp relancé."
    end
  end
end
