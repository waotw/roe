import { Controller } from "@hotwired/stimulus";

// Contextual ACCOUNT ▼ dropdown shown in the page editor only when editing
// the member account page (page_type: account). Deliberately self-contained
// so editor_controller is never touched.
export default class extends Controller {
  static targets = ["menu"];

  connect() {
    this._onOutsideClick = (e) => {
      if (!this.element.contains(e.target)) this.close();
    };
    this._onKeydown = (e) => {
      if (e.key === "Escape") this.close();
    };
    document.addEventListener("click", this._onOutsideClick);
    document.addEventListener("keydown", this._onKeydown);
  }

  disconnect() {
    document.removeEventListener("click", this._onOutsideClick);
    document.removeEventListener("keydown", this._onKeydown);
  }

  toggle(event) {
    event.preventDefault();
    event.stopPropagation();
    const ta = this.textarea();
    if (ta) this.savedPos = ta.selectionStart;
    this.menuTarget.classList.toggle("hidden");
  }

  close() {
    if (this.hasMenuTarget) this.menuTarget.classList.add("hidden");
  }

  insert(event) {
    event.preventDefault();
    const kind = event.currentTarget.dataset.accountKind;
    const section = event.currentTarget.dataset.accountSection;
    this.close();

    const block = kind === "lifetime-collection"
      ? "```collection\nsource: posts\nshow_lifetime: only\n```"
      : `\`\`\`account\nshow: ${section}\n\`\`\``;

    const ta = this.textarea();
    if (!ta) return;

    const pos = this.savedPos ?? ta.selectionStart ?? ta.value.length;
    const before = ta.value.slice(0, pos);
    const after = ta.value.slice(pos);
    const prefix = before.length > 0 && !before.endsWith("\n\n")
      ? (before.endsWith("\n") ? "\n" : "\n\n")
      : "";
    const suffix = after.length > 0 && !after.startsWith("\n") ? "\n\n" : "\n";
    const text = prefix + block + suffix;

    ta.focus({ preventScroll: true });
    ta.setSelectionRange(pos, pos);
    document.execCommand("insertText", false, text);
    const end = pos + text.length;
    ta.setSelectionRange(end, end);
  }

  textarea() {
    const form = this.element.closest("form");
    return form?.querySelector("textarea[data-editor-target='content'], textarea[name*='content']");
  }
}
