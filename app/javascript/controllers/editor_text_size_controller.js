import { Controller } from "@hotwired/stimulus";

// Isolated text-size control for the admin Markdown editor.
// Adjusts --roe-editor-font-size on the enclosing markdown-editor wrapper so
// both the plain textarea and CodeMirror (.roe-md-editor) scale together,
// persisted in localStorage.
const SIZES = [14, 16, 18, 20, 22, 24];
const DEFAULT_SIZE = 16;
const STORAGE_KEY = "roe_editor_font_size";

export default class extends Controller {
  static targets = ["decreaseBtn", "increaseBtn", "label"];

  connect() {
    this.editorWrapper = this.element.closest('[data-controller~="markdown-editor"]');
    const saved = parseInt(localStorage.getItem(STORAGE_KEY) || "", 10);
    this.size = SIZES.includes(saved) ? saved : DEFAULT_SIZE;
    this.apply();
  }

  decrease() {
    const idx = SIZES.indexOf(this.size);
    if (idx > 0) {
      this.size = SIZES[idx - 1];
      this.saveAndApply();
    }
  }

  increase() {
    const idx = SIZES.indexOf(this.size);
    if (idx < SIZES.length - 1) {
      this.size = SIZES[idx + 1];
      this.saveAndApply();
    }
  }

  reset() {
    this.size = DEFAULT_SIZE;
    this.saveAndApply();
  }

  saveAndApply() {
    if (this.size === DEFAULT_SIZE) {
      localStorage.removeItem(STORAGE_KEY);
    } else {
      localStorage.setItem(STORAGE_KEY, String(this.size));
    }
    this.apply();
  }

  apply() {
    if (this.editorWrapper) {
      if (this.size === DEFAULT_SIZE) {
        this.editorWrapper.removeAttribute("data-roe-editor-sized");
        this.editorWrapper.style.removeProperty("--roe-editor-font-size");
      } else {
        this.editorWrapper.setAttribute("data-roe-editor-sized", "true");
        this.editorWrapper.style.setProperty("--roe-editor-font-size", `${this.size}px`);
      }
    }

    if (this.hasLabelTarget) {
      this.labelTarget.textContent = `${this.size}px`;
    }
    if (this.hasDecreaseBtnTarget) {
      this.decreaseBtnTarget.disabled = this.size <= SIZES[0];
    }
    if (this.hasIncreaseBtnTarget) {
      this.increaseBtnTarget.disabled = this.size >= SIZES[SIZES.length - 1];
    }
  }
}
