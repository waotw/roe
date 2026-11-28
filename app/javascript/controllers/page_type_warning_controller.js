import { Controller } from "@hotwired/stimulus";

// The page editor's warning on a page Roe finds by its page_type
// (SystemPages). Hidden until someone is about to change it: shown while the
// select has the cursor, and kept while it holds a different value than the
// page was saved with. Kept apart from metadata_editor on purpose.
export default class extends Controller {
  static targets = ["select", "warning"];

  connect() {
    this.saved = this.selectTarget.value;
    this.refresh();
  }

  refresh() {
    const active = document.activeElement === this.selectTarget;
    this.warningTarget.hidden = !(active || this.selectTarget.value !== this.saved);
  }
}
