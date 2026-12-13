import { Controller } from "@hotwired/stimulus";

// Live font-size stepper and preview textarea for Settings → Editor (editor.yml).
// Supports − / + buttons (1px increments), typing a number directly, and
// Up / Down arrow keys while focused in the input.
export default class extends Controller {
  static targets = ["input", "preview", "decreaseBtn", "increaseBtn", "resetBtn"];
  static values = {
    min: { type: Number, default: 12 },
    max: { type: Number, default: 32 },
    default: { type: Number, default: 16 }
  };

  connect() {
    this.syncButtons(this.currentSize());
  }

  decrease() {
    this.setSize(this.currentSize() - 1);
  }

  increase() {
    this.setSize(this.currentSize() + 1);
  }

  reset() {
    this.setSize(this.defaultValue);
  }

  onKeydown(event) {
    if (event.key === "ArrowUp") {
      event.preventDefault();
      this.setSize(this.currentSize() + 1);
    } else if (event.key === "ArrowDown") {
      event.preventDefault();
      this.setSize(this.currentSize() - 1);
    }
  }

  onInput() {
    const parsed = parseInt(this.inputTarget.value.trim(), 10);
    if (Number.isNaN(parsed)) return;

    const clamped = this.clamp(parsed);
    this.applyPreview(clamped);
    this.syncButtons(clamped);
  }

  onBlur() {
    const parsed = parseInt(this.inputTarget.value.trim(), 10);
    const next = Number.isNaN(parsed) ? this.defaultValue : this.clamp(parsed);
    if (this.inputTarget.value !== String(next)) {
      this.inputTarget.value = String(next);
      this.inputTarget.dispatchEvent(new Event("input", { bubbles: true }));
    }
    this.applyPreview(next);
    this.syncButtons(next);
  }

  currentSize() {
    const parsed = parseInt(this.inputTarget.value.trim(), 10);
    return Number.isNaN(parsed) ? this.defaultValue : this.clamp(parsed);
  }

  setSize(value) {
    const next = this.clamp(value);
    this.inputTarget.value = String(next);
    this.applyPreview(next);
    this.syncButtons(next);
    // Notify the surrounding config form controller (unsaved changes / YAML sync)
    this.inputTarget.dispatchEvent(new Event("input", { bubbles: true }));
  }

  clamp(value) {
    return Math.min(this.maxValue, Math.max(this.minValue, value));
  }

  applyPreview(size) {
    if (this.hasPreviewTarget) {
      this.previewTarget.style.fontSize = `${size}px`;
    }
  }

  syncButtons(size) {
    if (this.hasDecreaseBtnTarget) {
      this.decreaseBtnTarget.disabled = size <= this.minValue;
    }
    if (this.hasIncreaseBtnTarget) {
      this.increaseBtnTarget.disabled = size >= this.maxValue;
    }
    if (this.hasResetBtnTarget) {
      this.resetBtnTarget.classList.toggle("hidden", size === this.defaultValue);
    }
  }
}
