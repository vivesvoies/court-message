import { Controller } from "@hotwired/stimulus"

// Connects to data-controller="expiry": removes the element when its time
// has passed (data-expiry-at-value, ISO 8601), so a page left open does not
// keep a cue that no longer holds, such as the end of a WhatsApp window.
export default class extends Controller {
  static values = { at: String }

  connect() {
    const delay = Date.parse(this.atValue) - Date.now()
    if (Number.isNaN(delay)) return
    // setTimeout overflows past ~24.8 days; a window lasts 24 hours.
    this.timer = setTimeout(() => this.element.remove(), Math.min(Math.max(delay, 0), 2 ** 31 - 1))
  }

  disconnect() {
    clearTimeout(this.timer)
  }
}
