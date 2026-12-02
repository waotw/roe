import { Controller } from "@hotwired/stimulus"

// Sends a form as soon as a file is chosen, so a ZIP goes straight to the
// review like a folder does (folder_upload_controller), with no second
// click. The form's own submit button stays for browsers without JavaScript.
export default class extends Controller {
  static targets = ["input", "status"]

  submit() {
    if (!this.inputTarget.files.length) return

    // COPY: ZIP upload progress
    if (this.hasStatusTarget) this.statusTarget.textContent = `Uploading ${this.inputTarget.files[0].name}…`
    this.inputTarget.closest("form").requestSubmit()
  }
}
