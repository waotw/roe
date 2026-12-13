import { Controller } from "@hotwired/stimulus";

// Sends a chosen folder to File Imports in batches, then opens the review.
// Rack takes at most 128 files per request and a site's folder often has
// more, so the files go up `batch` at a time (Admin::FileImportsController
// #folder_files), each with its path inside the folder.
export default class extends Controller {
  static targets = ["input", "status"];
  static values = {
    url: String,
    reviewUrl: String,
    batch: { type: Number, default: 100 },
  };

  // Settings and tool folders: never content, and often thousands of files.
  static SKIP =
    /(^|\/)(\.git|node_modules|__MACOSX|\.DS_Store|Thumbs\.db)(\/|$)/;

  async upload() {
    const selected = Array.from(this.inputTarget.files);
    if (selected.length === 0) return;

    const files = selected.filter(
      (file) =>
        !this.constructor.SKIP.test(file.webkitRelativePath || file.name),
    );
    if (files.length === 0) {
      this.say("No files found in that folder.", true);
      this.inputTarget.value = "";
      return;
    }

    this.inputTarget.disabled = true;
    let token = null;
    try {
      for (let start = 0; start < files.length; start += this.batchValue) {
        this.say(
          `Uploading ${Math.min(start + this.batchValue, files.length)} of ${files.length} files…`,
        );
        const form = new FormData();
        if (token) form.append("token", token);
        files.slice(start, start + this.batchValue).forEach((file) => {
          form.append("files[]", file);
          form.append("paths[]", file.webkitRelativePath || file.name);
        });
        const response = await fetch(this.urlValue, {
          method: "POST",
          body: form,
          headers: {
            "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')
              ?.content,
            Accept: "application/json",
          },
        });
        const data = await response.json().catch(() => ({}));
        if (!response.ok)
          throw new Error(
            data.error || `The upload stopped (${response.status}).`,
          );
        token = data.token;
      }
      this.say("Reading the files…");
      window.location.href = `${this.reviewUrlValue}?token=${encodeURIComponent(token)}`;
    } catch (error) {
      this.say(error.message, true);
      this.inputTarget.disabled = false;
      this.inputTarget.value = "";
    }
  }

  say(text, problem = false) {
    this.statusTarget.textContent = text;
    this.statusTarget.classList.toggle("text-red-700", problem);
    this.statusTarget.classList.toggle("text-gray-500", !problem);
  }
}
