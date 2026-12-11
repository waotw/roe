import { Controller } from "@hotwired/stimulus";

// Keeps shared/help_tooltip bubbles inside the viewport on hover/focus.
// Uses fixed positioning computed from the trigger's rect so tooltips near the
// right, left, top, or bottom edge never clip offscreen.
export default class extends Controller {
  static targets = ["bubble"];
  static values = { position: { type: String, default: "right" } };

  show() {
    if (!this.hasBubbleTarget) return;
    const bubble = this.bubbleTarget;
    const trigger = this.element.getBoundingClientRect();
    const pad = 12;
    const gap = 8;

    // Make visible off-layout to measure exact rendered width & height
    bubble.style.position = "fixed";
    bubble.style.left = "0px";
    bubble.style.top = "0px";
    bubble.style.right = "auto";
    bubble.style.bottom = "auto";
    bubble.style.transform = "none";
    bubble.classList.remove("hidden");

    const rect = bubble.getBoundingClientRect();
    const vw = window.innerWidth;
    const vh = window.innerHeight;

    let left;
    let top;

    const pref = this.positionValue;
    if (pref === "top" || pref === "bottom") {
      left = trigger.left + (trigger.width - rect.width) / 2;
      if (pref === "top" && trigger.top - gap - rect.height >= pad) {
        top = trigger.top - gap - rect.height;
      } else if (trigger.bottom + gap + rect.height <= vh - pad) {
        top = trigger.bottom + gap;
      } else {
        top = trigger.top - gap - rect.height;
      }
    } else {
      top = trigger.top + (trigger.height - rect.height) / 2;
      const fitsRight = trigger.right + gap + rect.width <= vw - pad;
      const fitsLeft = trigger.left - gap - rect.width >= pad;

      if (pref === "left") {
        left = fitsLeft ? trigger.left - gap - rect.width : trigger.right + gap;
      } else {
        left = fitsRight ? trigger.right + gap : trigger.left - gap - rect.width;
      }
    }

    // Clamp inside viewport bounds
    left = Math.max(pad, Math.min(left, vw - rect.width - pad));
    top = Math.max(pad, Math.min(top, vh - rect.height - pad));

    bubble.style.left = `${Math.round(left)}px`;
    bubble.style.top = `${Math.round(top)}px`;
  }

  hide() {
    if (!this.hasBubbleTarget) return;
    this.bubbleTarget.classList.add("hidden");
  }
}
