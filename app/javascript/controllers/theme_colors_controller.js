import { Controller } from "@hotwired/stimulus"

// File Imports review: each starter-theme colour variable has a swatch
// beside its <select>; this keeps the swatch showing the chosen colour, or
// Roe's default when that's chosen.
export default class extends Controller {
  static targets = ["swatch"]

  update(event) {
    const select = event.target
    const swatch = select.closest("label")?.querySelector("[data-theme-colors-target=swatch]")
    if (!swatch) return

    swatch.style.backgroundColor = select.value || select.dataset.default || "transparent"
  }
}
