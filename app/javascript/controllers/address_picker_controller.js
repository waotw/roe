import { Controller } from "@hotwired/stimulus";
import { load, loaded, rank, detail } from "markdown_editor/link_targets";

// The link list for a field that takes an address, not Markdown: the 404
// list's "Redirect to". The same list as the editor (link_targets.js), open
// as soon as the field has the cursor, no / needed; typing narrows it, and
// picking writes the item's address (/posts/x, /about). An address nothing
// matches (https://elsewhere…) closes the list and is kept as typed.
//
// Its own controller, on the table, listening for every text field in it.
export default class extends Controller {
  connect() {
    this.onInput = (e) => this.update(e.target);
    this.onFocus = (e) => this.update(e.target);
    // A click on a field that already has the cursor (after Escape) reopens it.
    this.onClick = (e) => this.update(e.target);
    this.onKey = (e) => this.key(e);
    this.onBlur = () => setTimeout(() => this.close(), 150);
    this.onScroll = () => this.place();
    this.element.addEventListener("input", this.onInput);
    this.element.addEventListener("focusin", this.onFocus);
    this.element.addEventListener("click", this.onClick);
    this.element.addEventListener("keydown", this.onKey, true);
    this.element.addEventListener("focusout", this.onBlur);
    window.addEventListener("scroll", this.onScroll, true);
  }

  disconnect() {
    this.element.removeEventListener("input", this.onInput);
    this.element.removeEventListener("focusin", this.onFocus);
    this.element.removeEventListener("click", this.onClick);
    this.element.removeEventListener("keydown", this.onKey, true);
    this.element.removeEventListener("focusout", this.onBlur);
    window.removeEventListener("scroll", this.onScroll, true);
    this.menu?.remove();
  }

  async update(el) {
    if (!(el instanceof HTMLInputElement) || el.type !== "text") return;
    if (!loaded()) await load();

    // rank() ignores a leading /, so "/about" and "about" find the same.
    const list = rank(el.value, null);
    if (!list.length) return this.close();
    this.open(el, list);
  }

  open(el, list) {
    this.input = el;
    this.list = list;
    this.selected = 0;
    if (!this.menu) {
      this.menu = document.createElement("ul");
      this.menu.className = "roe-field-link-picker";
      this.menu.setAttribute("role", "listbox");
      this.menu.dataset.test = "address-picker";
      // mousedown, not click: the field mustn't lose focus first.
      this.menu.addEventListener("mousedown", (e) => {
        const li = e.target.closest("li");
        if (!li) return;
        e.preventDefault();
        this.pick(Number(li.dataset.index));
      });
      document.body.appendChild(this.menu);
    }
    this.menu.replaceChildren(...list.map((item, i) => this.row(item, i)));
    this.menu.hidden = false;
    this.highlight();
    this.place();
  }

  row(item, i) {
    const li = document.createElement("li");
    li.dataset.index = i;
    li.setAttribute("role", "option");
    const title = document.createElement("span");
    title.className = "roe-field-link-title";
    title.textContent = item.title;
    const path = document.createElement("span");
    path.className = "roe-field-link-path";
    path.textContent = item.address || detail(item);
    li.append(title, path);
    if (item.draft) {
      const draft = document.createElement("span");
      draft.className = "roe-field-link-draft";
      draft.textContent = "DRAFT";
      li.append(draft);
    }
    return li;
  }

  place() {
    if (!this.menu || this.menu.hidden || !this.input) return;
    const box = this.input.getBoundingClientRect();
    this.menu.style.top = `${box.bottom + 4}px`;
    this.menu.style.left = `${Math.max(8, Math.min(box.left, window.innerWidth - this.menu.offsetWidth - 8))}px`;
  }

  highlight() {
    [...this.menu.children].forEach((li, i) => li.toggleAttribute("aria-selected", i === this.selected));
    this.menu.children[this.selected]?.scrollIntoView({ block: "nearest" });
  }

  key(e) {
    if (!this.menu || this.menu.hidden || e.target !== this.input) return;
    const moves = { ArrowDown: 1, ArrowUp: -1 };
    if (e.key in moves) {
      this.selected = (this.selected + moves[e.key] + this.list.length) % this.list.length;
      this.highlight();
    } else if (e.key === "Enter" || e.key === "Tab") {
      this.pick(this.selected);
    } else if (e.key === "Escape") {
      this.close();
    } else {
      return;
    }
    e.preventDefault();
    e.stopPropagation();
  }

  pick(index) {
    const item = this.list?.[index];
    if (!item || !this.input) return;
    this.input.value = item.address;
    this.close();
  }

  close() {
    if (this.menu) this.menu.hidden = true;
    this.list = null;
  }
}
