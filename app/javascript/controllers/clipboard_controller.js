import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [ "source" ]

  copy() {
    const content = this.sourceTarget.innerText;
    navigator.clipboard.writeText(content);
  }

  // « Insérer »: the message box of the open conversation takes the words
  // (message_box_controller#insertText); with none on the page, they are
  // copied instead.
  insert() {
    const text = this.sourceTarget.innerText.trim();
    const event = new CustomEvent("templates:insert", { detail: { text }, cancelable: true });
    window.dispatchEvent(event);
    if (!event.defaultPrevented) navigator.clipboard?.writeText(text);
  }
}
