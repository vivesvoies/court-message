import { Controller } from "@hotwired/stimulus"

// Connects to data-controller="reveal": shows the element when its time
// has come (data-reveal-at-value, ISO 8601), so a page left open offers an
// action as soon as it holds, such as « Envoyer par SMS » under a WhatsApp
// message that was not confirmed.
export default class extends Controller {
  static values = { at: String }

  connect() {
    const delay = Date.parse(this.atValue) - Date.now()
    if (Number.isNaN(delay)) return
    this.timer = setTimeout(() => { this.element.hidden = false }, Math.min(Math.max(delay, 0), 2 ** 31 - 1))
  }

  disconnect() {
    clearTimeout(this.timer)
  }
}
