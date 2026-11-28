import { Controller } from "@hotwired/stimulus"

// Connects to data-controller="delivery-confirmation" on the status of a
// message waiting for its provider's confirmation: when the window closes
// with no news, "Envoi en cours…" becomes "Envoi non confirmé". News that
// comes later replaces the whole message through its Turbo broadcast.
export default class extends Controller {
  static targets = ["label", "icon"]
  static values = { unconfirmedAt: String, label: String }

  connect() {
    const delay = Date.parse(this.unconfirmedAtValue) - Date.now()
    this.timer = setTimeout(() => this.markUnconfirmed(), Math.max(delay, 0))
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  markUnconfirmed() {
    this.labelTarget.textContent = this.labelValue
    this.iconTarget.hidden = false
  }
}
