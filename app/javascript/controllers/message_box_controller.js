import { Controller } from "@hotwired/stimulus"
import { count } from "sms-length";

// Connects to data-controller="message-box". The channel line under the
// box (messages/_channel) says what will happen to the message: on
// WhatsApp, by SMS with its number of SMS, or nothing (our SMS don't reach
// the person, and WhatsApp can't): then only « Envoyer quand même » sends,
// with a click. The line is replaced by a broadcast when that changes, and
// switches by itself when a WhatsApp window closes. A photo or a PDF can be
// joined only while it says WhatsApp.
export default class extends Controller {
  static targets = ["textarea", "counter", "channel", "segments", "send", "sendAnyway",
    "file", "attach", "attachOff", "fileChosen", "fileName", "token"];

  disconnect() {
    clearTimeout(this.switchTimer)
  }

  channelTargetConnected(channel) {
    this.applyState(channel.dataset.state)
    clearTimeout(this.switchTimer)
    const at = Date.parse(channel.dataset.switchAt)
    if (Number.isNaN(at)) return
    // setTimeout overflows past ~24.8 days; a window lasts 24 hours.
    this.switchTimer = setTimeout(() => this.switchChannel(channel), Math.min(Math.max(at - Date.now(), 0), 2 ** 31 - 1))
  }

  switchChannel(channel) {
    const later = channel.querySelector("template")
    if (!later) return
    channel.replaceChildren(later.content.cloneNode(true))
    channel.dataset.state = channel.dataset.laterState
    delete channel.dataset.switchAt
    this.applyState(channel.dataset.state)
  }

  applyState(state) {
    this.state = state
    if (this.hasSendTarget) this.sendTarget.hidden = state === "blocked"
    if (this.hasSendAnywayTarget) this.sendAnywayTarget.hidden = state !== "blocked"
    if (this.hasAttachTarget) this.attachTarget.hidden = state !== "whatsapp"
    if (this.hasAttachOffTarget) this.attachOffTarget.hidden = state === "whatsapp"
    this.input()
  }

  keydown(event) {
    switch (event.key) {
      case "Enter":
        if (!event.altKey && !event.shiftKey) {
          event.preventDefault();
          if (this.state === "blocked") return;
          this.element.requestSubmit();
          return;
        }
        break;
    }
  }
  input() {
    if (!this.hasTextareaTarget) return
    const stats = count(this.textareaTarget.value);
    const sms = this.state !== "whatsapp"
    if (this.hasCounterTarget) this.counterTarget.innerHTML = sms ? this._formatStats(stats) : "";
    if (this.hasSegmentsTarget) this.segmentsTarget.textContent = stats.messages > 0 ? ` · ${stats.messages} SMS` : "";
  }
  // Keeps the agent's words (and file) when the message was not sent.
  reset(event) {
    if (event.detail.success) {
      this.element.reset();
      this.fileChosen();
      this.renewToken();
    }
    this.input();
  }
  beforeSubmit(event) {
    if (this.textareaTarget.value.trim() === "" && !this.hasFile()) {
      event.detail.formSubmission.stop();
    }
  }

  hasFile() {
    return this.hasFileTarget && this.fileTarget.files.length > 0
  }

  // Shows which file goes with the message, and lets the agent take it off.
  fileChosen() {
    // A new file is a new message: never mistaken for the last one sent.
    this.renewToken()
    if (!this.hasFileChosenTarget) return
    const file = this.hasFile() ? this.fileTarget.files[0] : null
    this.fileChosenTarget.hidden = !file
    this.fileNameTarget.textContent = file ? file.name : ""
  }

  // The form's token says « this is the same message, sent again ».
  renewToken() {
    if (!this.hasTokenTarget) return
    // randomUUID needs HTTPS (or localhost); the fallback has the same shape.
    const token = crypto.randomUUID ? crypto.randomUUID() :
      "10000000-1000-4000-8000-100000000000".replace(/[018]/g, c => (c ^ crypto.getRandomValues(new Uint8Array(1))[0] & 15 >> c / 4).toString(16))
    this.tokenTarget.value = token
    this.tokenTarget.defaultValue = token
  }

  clearFile() {
    this.fileTarget.value = ""
    this.fileChosen()
  }

  _formatStats({ length, messages, characterPerMessage }) {
    if (messages === 0) {
      return null;
    }
    return `${length}/${characterPerMessage}`;
  }
}
