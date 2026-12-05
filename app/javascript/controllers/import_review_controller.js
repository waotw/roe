import { Controller } from "@hotwired/stimulus"

// Keeps the File Imports review screen in sync as the user changes choices:
// - "Kinds of post" only counts files currently set to import as posts
//   (hiding a row — or the whole section — when set to Page or Skip).
// - Navigation and Footer labels + helper notes update live as you switch
//   Header/Sidebar or Replace/Import as *.imported.md/Skip.
export default class extends Controller {
  static targets = ["markupCard", "markupRow", "navBox", "navNote", "footerBox", "footerNote"]

  connect() {
    this.refresh()
  }

  refresh(event) {
    this.refreshMarkupKinds()
    this.refreshNav(event)
    this.refreshFooter()
  }

  refreshMarkupKinds() {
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

  refreshNav(event) {
    if (!this.hasNavBoxTarget || !this.hasNavNoteTarget) return

    const target = this.navBoxTarget.querySelector('input[name="nav_target"]:checked')?.value || "header"
    const defaults = JSON.parse(this.navBoxTarget.dataset.navDefaults || "{}")
    const isDefault = Boolean(defaults[target])

    // When the user switches between Header and Sidebar, snap the action to
    // the safe recommendation for that slot (unless they explicitly picked Skip).
    if (event?.target?.name === "nav_target") {
      const current = this.navBoxTarget.querySelector('input[name="nav_action"]:checked')?.value
      if (current !== "skip") {
        const recommended = isDefault ? "replace" : "imported"
        const radio = this.navBoxTarget.querySelector(`input[name="nav_action"][value="${recommended}"]`)
        if (radio) radio.checked = true
      }
    }

    const sideWrap = this.navBoxTarget.querySelector("[data-nav-side-wrap]")
    if (sideWrap) sideWrap.classList.toggle("hidden", target !== "sidebar")

    this.navBoxTarget.querySelectorAll("[data-nav-active-file]").forEach((el) => {
      el.textContent = `${target}.md`
    })
    this.navBoxTarget.querySelectorAll("[data-nav-imported-file]").forEach((el) => {
      el.textContent = `${target}.imported.md`
    })

    const action = this.navBoxTarget.querySelector('input[name="nav_action"]:checked')?.value || "imported"
    if (action === "skip") {
      this.navNoteTarget.textContent = "Navigation won't be imported."
    } else if (action === "imported") {
      const lead = isDefault ? "This will be saved" : `Your ${target} already has content, so this will be saved`
      this.navNoteTarget.innerHTML = `${lead} as <code>${target}.imported.md</code> in Layouts. Your current ${target} stays untouched, and you can copy what you need from the imported file.`
    } else {
      this.navNoteTarget.innerHTML = `This will replace <code>${target}.md</code>. Any existing content is backed up to <code>${target}.replaced.md</code> in Layouts first.`
    }
  }

  refreshFooter() {
    if (!this.hasFooterBoxTarget || !this.hasFooterNoteTarget) return

    const isDefault = this.footerBoxTarget.dataset.footerIsDefault === "true"
    const action = this.footerBoxTarget.querySelector('input[name="footer_target"]:checked')?.value || "imported"
    if (action === "skip") {
      this.footerNoteTarget.textContent = "The footer won't be imported."
    } else if (action === "imported") {
      const lead = isDefault ? "This will be saved" : "Your footer already has content, so this will be saved"
      this.footerNoteTarget.innerHTML = `${lead} as <code>footer.imported.md</code> in Layouts. Your current footer stays untouched, and you can copy what you need from the imported file.`
    } else {
      this.footerNoteTarget.innerHTML = `This will replace <code>footer.md</code>. Any existing content is backed up to <code>footer.replaced.md</code> in Layouts first.`
    }
  }
}
