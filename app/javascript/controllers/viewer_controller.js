import { Controller } from "@hotwired/stimulus"

// Connects to data-controller="viewer"
export default class extends Controller {
  static targets = [ "conversationIndicator" ];
  static outlets = [ "conversation-list", "tab-bar" ];

  connect() {
    this.element.addEventListener("tabbarchange", this.tabBarChange.bind(this));
  }

  menuOpen() {
    this.tabBarOutlet.setActiveTab({ id: "home" });
  }

  menuClose() {
    this.tabBarOutlet.setActiveTab({ id: "conversations" });
  }
  
  tabBarChange(params) {
    this.visit(params.label);
  }

  menuVisit(label) {
    this.visit(label);
    this.tabBarOutlet.setActiveTab({ id: label });
  }

  visit(label) {
    this.element.className = this.element.className.replace(/\bViewer--detail-\S+/g, "");
    this.element.className = this.element.className.replace(/\bViewer--tab-\S+/g, "");
    this.element.classList.add(`Viewer--tab-${label}`);
  }

  // On a phone, keeps the contact page in view when a link inside the
  // conversation opens it, as the "Répertoire" tab would.
  showContacts() {
    this.menuVisit("contacts");
  }

  showDetailView() {
    this.element.classList.add("Viewer--detail-visible");
  }
  hideDetailView() {
    this.element.classList.remove("Viewer--detail-visible");
  }

  conversationIndicatorTargetConnected(e) {
    this.showDetailView();
  }
  conversationIndicatorTargetDisconnected(e) {
    this.hideDetailView();
  }
}
