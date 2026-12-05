import { Controller } from "@hotwired/stimulus"

// An import's report while the link check it asked for runs: "Checking
// links" with the spinner Roe shows while it reads a duration
// (duration_detect_controller.js), asking the server every few seconds and
// swapping in the result when it's ready (Admin::ImportLinkChecksController
// answers 204 until then). After a few minutes it stops asking and says so.
const SPINNER = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"
const SPIN_MS = 120
const POLL_MS = 2000
const GIVE_UP_MS = 3 * 60 * 1000

export default class extends Controller {
  static targets = ["status", "slow"]
  static values = { url: String }

  connect() {
    this.label = this.statusTarget.textContent.trim()
    let frame = 0
    const draw = () => { this.statusTarget.textContent = `${SPINNER[frame++ % SPINNER.length]} ${this.label}` }
    draw()
    this.spin = setInterval(draw, SPIN_MS)
    this.started = Date.now()
    this.poll = setTimeout(() => this.check(), POLL_MS)
  }

  disconnect() {
    clearInterval(this.spin)
    clearTimeout(this.poll)
  }

  async check() {
    try {
      const response = await fetch(this.urlValue, { headers: { Accept: "text/html" } })
      if (response.status === 200) {
        this.element.outerHTML = await response.text()
        return
      }
    } catch (_) {
      // A dropped request is retried on the next turn.
    }

    if (Date.now() - this.started > GIVE_UP_MS) {
      clearInterval(this.spin)
      this.statusTarget.classList.add("hidden")
      this.slowTarget.classList.remove("hidden")
      return
    }
    this.poll = setTimeout(() => this.check(), POLL_MS)
  }
}
