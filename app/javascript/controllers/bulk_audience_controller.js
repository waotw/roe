import { Controller } from "@hotwired/stimulus";

// Bulk audience dropdown for the posts index toolbar.
// Restricting access (everyone -> paid/lifetime, paid -> lifetime) submits
// immediately. Opening access (lifetime -> paid/everyone, paid -> everyone)
// asks for confirmation first so a bulk click can't accidentally un-gate posts.
const AUDIENCE_RANK = {
  everyone: 0,
  paid: 1,
  only_paid: 1,
  lifetime: 2,
};

export default class extends Controller {
  static targets = ["menu", "form", "audienceInput", "fields", "modal", "summary"];
  static values = { noun: String, nounPlural: String };

  connect() {
    this.onOutsideClick = (event) => {
      if (!this.element.contains(event.target)) this.closeMenu();
    };
  }

  disconnect() {
    document.removeEventListener("click", this.onOutsideClick);
  }

  toggle(event) {
    event.preventDefault();
    event.stopPropagation();
    const open = this.menuTarget.classList.contains("hidden");
    if (open) {
      this.menuTarget.classList.remove("hidden");
      document.addEventListener("click", this.onOutsideClick);
    } else {
      this.closeMenu();
    }
  }

  closeMenu() {
    this.menuTarget.classList.add("hidden");
    document.removeEventListener("click", this.onOutsideClick);
  }

  selectedCheckboxes() {
    const scope = this.element.closest('[data-controller~="bulk-select"]');
    if (!scope) return [];
    return Array.from(
      scope.querySelectorAll('[data-bulk-select-target="checkbox"]'),
    ).filter((cb) => cb.checked && cb.offsetParent !== null);
  }

  choose(event) {
    event.preventDefault();
    const targetAudience = event.currentTarget.dataset.audience;
    const selected = this.selectedCheckboxes();
    this.closeMenu();
    if (selected.length === 0) return;

    this.populateForm(targetAudience, selected);

    const targetRank = AUDIENCE_RANK[targetAudience] ?? 0;
    const downgrades = selected.filter((cb) => {
      const currentRank = AUDIENCE_RANK[cb.dataset.audience || "everyone"] ?? 0;
      return targetRank < currentRank;
    });

    if (downgrades.length === 0) {
      this.formTarget.requestSubmit();
      return;
    }

    const lifetimeDown = downgrades.filter(
      (cb) => cb.dataset.audience === "lifetime",
    ).length;
    const paidDown = downgrades.length - lifetimeDown;

    const parts = [];
    if (lifetimeDown > 0) {
      parts.push(
        `${lifetimeDown} lifetime ${lifetimeDown === 1 ? this.nounValue : this.nounPluralValue}`,
      );
    }
    if (paidDown > 0) {
      parts.push(
        `${paidDown} paid ${paidDown === 1 ? this.nounValue : this.nounPluralValue}`,
      );
    }

    const destination =
      targetAudience === "everyone"
        ? "publicly visible to everyone"
        : "visible to all paid members";

    this.summaryTarget.textContent = `This will make ${parts.join(" and ")} ${destination}.`;
    this.modalTarget.classList.remove("hidden");
  }

  submitConfirmed() {
    this.modalTarget.classList.add("hidden");
    this.formTarget.requestSubmit();
  }

  cancel() {
    this.modalTarget.classList.add("hidden");
  }

  populateForm(targetAudience, selected) {
    this.audienceInputTarget.value = targetAudience;
    this.fieldsTarget.replaceChildren();
    selected.forEach((cb) => {
      const input = document.createElement("input");
      input.type = "hidden";
      input.name = "ids[]";
      input.value = cb.dataset.id;
      this.fieldsTarget.appendChild(input);
    });
  }
}
