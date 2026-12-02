import { Controller } from "@hotwired/stimulus"

// Keeps the File Imports review screen in sync as the user changes group or
// single-file choices: the "Kinds of post" section only counts files that
// will actually be imported as posts (hiding a row — or the whole section —
// when its files are set to Page or Skip).
export default class extends Controller {
  static targets = ["markupCard", "markupRow"]

  connect() {
    this.refresh()
  }

  refresh() {
    if (!this.hasMarkupCardTarget) return

    const groupChoices = {}
    this.element.querySelectorAll('input[type="radio"][name^="groups["]:checked').forEach((radio) => {
      const key = radio.name.slice("groups[".length, -1)
      groupChoices[key] = radio.value
    })

    const fileChoices = {}
    this.element.querySelectorAll('select[name^="kinds["]').forEach((select) => {
      const path = select.name.slice("kinds[".length, -1)
      fileChoices[path] = select.value
    })

    let anyVisible = false
    this.markupRowTargets.forEach((row) => {
      const docs = JSON.parse(row.dataset.markupDocs || "[]")
      let count = 0
      docs.forEach(({ path, group }) => {
        const own = fileChoices[path]
        const effective = own && own !== "group" ? own : (groupChoices[group] || "skip")
        if (effective === "post") count += 1
      })

      const countEl = row.querySelector("[data-markup-count]")
      if (countEl) countEl.textContent = `${count} ${count === 1 ? "post" : "posts"}`
      row.classList.toggle("hidden", count === 0)
      if (count > 0) anyVisible = true
    })

    this.markupCardTarget.classList.toggle("hidden", !anyVisible)
  }
}
