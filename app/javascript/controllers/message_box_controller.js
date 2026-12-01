import { Controller } from "@hotwired/stimulus"
import { count } from "sms-length";

// Connects to data-controller="message-box". The channel line under the
// box (messages/_channel) says what will happen to the message: on
// WhatsApp, by SMS with its number of SMS, or nothing (our SMS don't reach
// the person, and WhatsApp can't): then only « Envoyer quand même » sends,
// with a click. The line is replaced by a broadcast when that changes, and
// switches by itself when a WhatsApp window closes. A photo or a PDF can be
// joined only while it says WhatsApp.
//
// The team's modèles (« Rappel de rendez-vous ») replace the text box with
// their form: the « Modèle » button opens the list (`picker`), a modèle
// loads its form into `reminderFrame`, and the preview under it is
// rendered by the server, as it will be sent, with its own channel line
// (`reminderChannel`). « Texte libre » brings the text box back. The
// composer opens on the list when the person's WhatsApp window is closed
// and we start with them on WhatsApp.
//
// The list then offers free text « par SMS » and « par WhatsApp »: the
// latter (`knock` mode) is the text box with a subject (`knock`, whose
// fields are sent only in that mode) and its own channel line
// (`knockChannel`): the words wait for the person to tap a button.
export default class extends Controller {
  static targets = ["textarea", "counter", "channel", "segments", "send", "sendAnyway",
    "file", "attach", "attachOff", "fileChosen", "fileName", "token",
    "picker", "reminderFrame", "reminderChannel", "preview", "dateChip", "dateInput", "modeleButton",
    "knock", "knockChannel", "insertedHint"];

  connect() {
    this.openOnModeles = this.hasPickerTarget && !this.pickerTarget.hidden
    this.mode = this.openOnModeles ? "picker" : "free"
    this.showMode()
  }

  disconnect() {
    clearTimeout(this.switchTimer)
    clearTimeout(this.previewTimer)
  }

  // « Modèle »: the list of the team's modèles, in place of the text box.
  showModeles() {
    this.clearReminder()
    this.mode = "picker"
    this.showMode()
  }

  pickModele(event) {
    this.mode = "modele"
    this.reminderFrameTarget.src = event.currentTarget.dataset.url
    this.showMode()
  }

  freeText() {
    this.clearReminder()
    this.mode = "free"
    this.showMode()
    this.textareaTarget.focus()
  }

  // « par WhatsApp »: free words behind a knock.
  knockText() {
    this.clearReminder()
    this.mode = "knock"
    this.showMode()
    this.textareaTarget.focus()
  }

  get writing() {
    return this.mode === "free" || this.mode === "knock"
  }

  // The form's inputs leave with it: a free text never carries a modèle.
  clearReminder() {
    if (!this.hasReminderFrameTarget) return
    this.reminderFrameTarget.removeAttribute("src")
    this.reminderFrameTarget.replaceChildren()
  }

  showMode() {
    // The stylesheet lays a modèle's form out across the composer.
    this.element.dataset.mode = this.mode
    if (this.hasInsertedHintTarget && this.mode !== "picker") this.insertedHintTarget.hidden = true
    const free = this.mode === "free"
    const knock = this.mode === "knock"
    if (this.hasPickerTarget) this.pickerTarget.hidden = this.mode !== "picker"
    if (this.hasTextareaTarget) {
      this.textareaTarget.hidden = !this.writing
      this.textareaTarget.disabled = !this.writing
    }
    if (this.hasKnockTarget) {
      this.knockTarget.hidden = !knock
      this.knockTarget.querySelectorAll("input, select").forEach(field => { field.disabled = !knock })
    }
    if (this.hasChannelTarget) this.channelTarget.hidden = !free
    if (this.hasKnockChannelTarget) this.knockChannelTarget.hidden = !knock
    if (this.hasCounterTarget) this.counterTarget.hidden = !free
    if (free && this.hasChannelTarget) this.applyState(this.channelTarget.dataset.state)
    else if (knock) this.applyState("knock")
    else if (this.mode === "picker") this.applyState("picker")
  }

  // « Insérer » on one of the agent's texts (templates/_template): its words
  // go into the text box, at the cursor. A modèle's form gives way to the
  // text box, as « Texte libre » does. When free text may go by SMS or behind
  // a knock, the list stays open, says the words are ready, and they wait in
  // the text box until the agent picks how to send them.
  insertText(event) {
    if (!this.hasTextareaTarget) return
    event.preventDefault()
    const text = event.detail.text
    if (!this.writing && !this.hasKnockTarget) this.freeText()
    const area = this.textareaTarget
    if (this.writing) {
      area.setRangeText(text, area.selectionStart, area.selectionEnd, "end")
      area.focus()
    } else {
      this.showModeles()
      // A second click on « Insérer » does not add the words twice.
      if (!area.value.endsWith(text)) area.value = area.value.trim() === "" ? text : `${area.value}\n${text}`
      if (this.hasInsertedHintTarget) this.insertedHintTarget.hidden = false
    }
    this.input()
  }

  reminderChannelTargetConnected(channel) {
    if (this.mode === "modele") this.applyState(channel.dataset.state)
  }

  chooseDate(event) {
    this.dateInputTarget.value = event.currentTarget.dataset.date
    this.dateChanged()
  }

  dateChanged() {
    this.dateChipTargets.forEach(chip => {
      const on = chip.dataset.date === this.dateInputTarget.value
      chip.classList.toggle("ReminderForm__chip--on", on)
      chip.setAttribute("aria-pressed", on)
    })
    this.schedulePreview()
  }

  // The preview follows the fields, a moment after the last keystroke.
  schedulePreview() {
    if (this.mode !== "modele" || !this.hasPreviewTarget) return
    clearTimeout(this.previewTimer)
    this.previewTimer = setTimeout(() => {
      const params = new URLSearchParams()
      for (const [name, value] of new FormData(this.element)) {
        if (name.startsWith("message[fields]")) params.append(name, value)
      }
      params.set("conversation_id", this.element.querySelector("[name='message[conversation_id]']").value)
      params.set("team_template_id", this.element.querySelector("[name='message[team_template_id]']").value)
      this.previewTarget.src = `${this.previewTarget.dataset.url}?${params}`
    }, 200)
  }

  // A broadcast replaces the line when the person writes on WhatsApp or our
  // SMS stop reaching them. The window just opened on the list of modèles:
  // free text goes on WhatsApp now, so the text box comes back.
  channelTargetConnected(channel) {
    if ((this.mode === "picker" || this.mode === "knock") && channel.dataset.state === "whatsapp") this.mode = "free"
    if (this.mode === "free" || this.mode === undefined) this.applyState(channel.dataset.state)
    else channel.hidden = true
    if (this.mode === "free" && this.hasKnockTarget && !this.knockTarget.hidden) this.showMode()
    if (this.mode === "free" && this.hasTextareaTarget && this.textareaTarget.hidden) this.showMode()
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
    if (this.mode === "free") this.applyState(channel.dataset.state)
  }

  // "picker": nothing to send until a modèle or « Texte libre » is chosen.
  // "knock": on WhatsApp, behind a knock, without a file.
  applyState(state) {
    this.state = state
    const free = this.mode === "free"
    if (this.hasSendTarget) this.sendTarget.hidden = state === "blocked" || state === "picker"
    if (this.hasSendAnywayTarget) this.sendAnywayTarget.hidden = state !== "blocked"
    if (this.hasAttachTarget) this.attachTarget.hidden = !free || state !== "whatsapp"
    if (this.hasAttachOffTarget) this.attachOffTarget.hidden = !free || state === "whatsapp"
    this.input()
  }

  keydown(event) {
    switch (event.key) {
      case "Enter":
        if (!event.altKey && !event.shiftKey) {
          event.preventDefault();
          if (this.state === "blocked" || this.state === "picker") return;
          this.element.requestSubmit();
          return;
        }
        break;
    }
  }
  input() {
    if (this.mode === "modele") return this.schedulePreview()
    if (!this.hasTextareaTarget) return
    const stats = count(this.textareaTarget.value);
    const sms = this.state !== "whatsapp" && this.state !== "knock"
    if (this.hasCounterTarget) this.counterTarget.innerHTML = sms ? this._formatStats(stats) : "";
    if (this.hasSegmentsTarget) this.segmentsTarget.textContent = stats.messages > 0 ? ` · ${stats.messages} SMS` : "";
  }
  // Keeps the agent's words (and file) when the message was not sent.
  reset(event) {
    if (event.detail.success) {
      this.element.reset();
      this.fileChosen();
      this.renewToken();
      // A reminder sent: back to where the composer opened.
      if (this.mode === "modele" || this.mode === "knock") {
        this.clearReminder()
        this.mode = this.openOnModeles ? "picker" : "free"
        this.showMode()
      }
    }
    this.input();
  }
  beforeSubmit(event) {
    if (this.mode === "modele") return
    if (this.mode === "picker" || (this.textareaTarget.value.trim() === "" && !this.hasFile())) {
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
