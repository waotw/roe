import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  connect() {
    this.tooltip = this.createTooltip();
    this.hideTimeout = null;
    this.activeLink = null;

    // Event delegation on the controller root so tooltips keep working even
    // after preview_receiver replaces main.innerHTML on live edits.
    this.boundMouseOver = (e) => {
      const link = e.target.closest('a.footnote[href^="#fn:"]');
      if (!link || !this.element.contains(link) || link === this.activeLink) return;
      this.activeLink = link;
      this.showTooltip(link);
    };
    this.boundMouseOut = (e) => {
      if (!this.activeLink) return;
      const leaving = e.target.closest('a.footnote[href^="#fn:"]');
      if (leaving === this.activeLink && !this.activeLink.contains(e.relatedTarget)) {
        this.activeLink = null;
        this.scheduleHide();
      }
    };
    this.element.addEventListener("mouseover", this.boundMouseOver);
    this.element.addEventListener("mouseout", this.boundMouseOut);
  }

  disconnect() {
    if (this.boundMouseOver) this.element.removeEventListener("mouseover", this.boundMouseOver);
    if (this.boundMouseOut) this.element.removeEventListener("mouseout", this.boundMouseOut);
    this.tooltip?.remove();
    if (this.hideTimeout) clearTimeout(this.hideTimeout);
  }

  createTooltip() {
    const tooltip = document.createElement("div");
    tooltip.className = "footnote-tooltip";
    tooltip.style.position = "absolute";
    tooltip.style.display = "none";
    tooltip.style.pointerEvents = "auto"; // Explicitly enable pointer events

    tooltip.addEventListener("mouseenter", () => this.cancelHide());
    tooltip.addEventListener("mouseleave", () => this.scheduleHide());

    document.body.appendChild(tooltip);
    return tooltip;
  }

  showTooltip(link) {
    this.cancelHide();

    const footnoteId = link.getAttribute("href").substring(1);
    const footnoteElement = document.getElementById(footnoteId);

    if (!footnoteElement) return;

    const footnoteText = this.extractFootnoteText(footnoteElement);

    this.tooltip.innerHTML = footnoteText;
    this.tooltip.style.display = "block";
    this.positionTooltip(link);
  }

  scheduleHide() {
    this.hideTimeout = setTimeout(() => this.hideTooltip(), 300);
  }

  cancelHide() {
    if (this.hideTimeout) {
      clearTimeout(this.hideTimeout);
      this.hideTimeout = null;
    }
  }

  hideTooltip() {
    this.tooltip.style.display = "none";
  }

  positionTooltip(link) {
    const linkRect = link.getBoundingClientRect();
    const margin = 5;
    const edgeMargin = 34;

    // Position below link
    let x = linkRect.left + window.scrollX + margin;
    let y = linkRect.bottom + window.scrollY + margin;

    // Get tooltip dimensions (only once, after content is set)
    const tooltipRect = this.tooltip.getBoundingClientRect();

    // Check right edge
    const wouldOverflowRight =
      linkRect.left + tooltipRect.width > window.innerWidth - edgeMargin;
    if (wouldOverflowRight) {
      x = window.innerWidth - tooltipRect.width - edgeMargin + window.scrollX;
    }

    // Check bottom edge
    const wouldOverflowBottom =
      linkRect.bottom + tooltipRect.height > window.innerHeight - edgeMargin;
    if (wouldOverflowBottom) {
      y = linkRect.top + window.scrollY - tooltipRect.height - margin;
    }

    this.tooltip.style.left = `${Math.max(window.scrollX + edgeMargin, x)}px`;
    this.tooltip.style.top = `${y}px`;
  }

  extractFootnoteText(footnoteElement) {
    const clone = footnoteElement.cloneNode(true);
    const backref = clone.querySelector('a[href^="#fnref:"]');
    if (backref) backref.remove();
    return clone.innerHTML.trim();
  }
}
