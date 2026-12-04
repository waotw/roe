import { Controller } from "@hotwired/stimulus"

// A popup that opens straight away on hover or keyboard focus, for any
// trigger (shared/_hover_tip). It's placed against the window (position:
// fixed), so the index tables' overflow wrappers can't clip it — the reason
// shared/_help_tooltip's CSS-only popup isn't used there. Opens below the
// trigger, right edges lined up; above it when there's no room below.
const GAP = 6
const MARGIN = 8

export default class extends Controller {
  static targets = ["tip"]

  connect() {
    this.hideOnScroll = () => this.hide()
  }

  disconnect() {
    this.hide()
  }

  show() {
    const tip = this.tipTarget
    tip.classList.remove("hidden")
    const trigger = this.element.getBoundingClientRect()
    const box = tip.getBoundingClientRect()

    let left = trigger.right - box.width
    left = Math.max(MARGIN, Math.min(left, window.innerWidth - box.width - MARGIN))
    let top = trigger.bottom + GAP
    if (top + box.height > window.innerHeight - MARGIN) top = trigger.top - GAP - box.height

    tip.style.left = `${Math.round(left)}px`
    tip.style.top = `${Math.round(Math.max(MARGIN, top))}px`
    window.addEventListener("scroll", this.hideOnScroll, { passive: true, capture: true })
  }

  hide() {
    if (this.hasTipTarget) this.tipTarget.classList.add("hidden")
    window.removeEventListener("scroll", this.hideOnScroll, { capture: true })
  }
}
