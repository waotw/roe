import { Controller } from "@hotwired/stimulus";

// INSPECT: click something in the preview and see every rule in the theme
// that styles it, highlighted in the code, with PREV / NEXT to step through
// them like find.
//
// The rules are read from the editor's text, saved or not, and each one is
// tested with element.matches() on the clicked element, so the answer is the
// browser's own (theme_editor/matching.js has the details: :hover and
// ::before rules, @media blocks).
//
// Rules for the element in a state it isn't in right now (the play button
// while playing, a playlist while open) are listed too, in purple, labelled
// with the condition: `when [data-playing="true"]`.
//
// INSPECT stays on until INSPECTING is clicked again or Escape is pressed.
// While it's on, a click in the preview picks instead of following links. A
// shift-click goes through to the page as an ordinary click — press play,
// open a playlist — and the results follow the element's new state.
export default class extends Controller {
  static targets = ["panel", "button", "buttonLabel"];

  connect() {
    this.on = false;
    this.onLoad = (e) => this.preparePage(e.detail.doc, e.detail.win);
    this.onCss = () => this.positionOverlays();
    this.onChange = () => {
      this.cache = null;
      clearTimeout(this.changeTimer);
      this.changeTimer = setTimeout(
        () => this.on && this.picked && this.pick(this.picked, { keep: true }),
        300,
      );
    };
    this.element.addEventListener("theme-preview:load", this.onLoad);
    this.element.addEventListener("theme-preview:css", this.onCss);
    this.element.addEventListener("css-editor:change", this.onChange);
  }

  disconnect() {
    this.element.removeEventListener("theme-preview:load", this.onLoad);
    this.element.removeEventListener("theme-preview:css", this.onCss);
    this.element.removeEventListener("css-editor:change", this.onChange);
    clearTimeout(this.changeTimer);
  }

  get frame() {
    return this.element.querySelector(".te-preview iframe");
  }

  // ── On and off ──────────────────────────────────────────────────────────

  async toggle() {
    if (this.on) this.stop();
    else await this.start();
  }

  async start() {
    if (!this.element.cssEditor) return;
    if (!this.modules) {
      const [rules, matching] = await Promise.all([
        import("theme_editor/css_rules"),
        import("theme_editor/matching"),
      ]);
      this.modules = { rules, matching };
    }
    this.on = true;
    this.picked = null;
    this.buttonTarget.setAttribute("aria-pressed", "true");
    this.buttonLabelTarget.textContent = "◎ Inspecting";
    this.panelTarget.classList.remove("hidden");
    this.renderHint();
    try {
      const doc = this.frame.contentDocument;
      if (doc) this.preparePage(doc, this.frame.contentWindow);
    } catch {
      // another site's page: nothing to inspect
    }
  }

  stop() {
    this.on = false;
    this.picked = null;
    this.buttonTarget.setAttribute("aria-pressed", "false");
    this.buttonLabelTarget.textContent = "◎ Inspect";
    this.panelTarget.classList.add("hidden");
    this.panelTarget.replaceChildren();
    this.element.cssEditor?.setInspectRanges([]);
    this.teardownPage();
  }

  escape(e) {
    if (
      e.key === "Escape" &&
      this.on &&
      !e.target.closest?.("dialog, .cm-panels, .te-page-menu")
    )
      this.stop();
  }

  // ── In the preview ──────────────────────────────────────────────────────

  preparePage(doc, win) {
    this.teardownPage();
    this.picked = null;
    if (!this.on) return;
    if (this.panelTarget.querySelector(".te-inspect-rules")) this.renderHint();
    this.element.cssEditor?.setInspectRanges([]);

    this.doc = doc;
    this.win = win;
    const style = doc.createElement("style");
    style.dataset.themeEditorInspect = "";
    // Roe's own marks, drawn over the site: an id each, so the theme can't
    // reach them, and no pointer events, so they never get picked.
    style.textContent = `
      #te-hover, #te-picked { position: fixed; z-index: 2147483646; pointer-events: none; box-sizing: border-box; }
      #te-hover { outline: 1px dashed #2563eb; background: rgb(37 99 235 / 0.06); }
      #te-hover-tag { position: absolute; left: -1px; bottom: 100%; white-space: nowrap;
        font: 10px/1.4 ui-monospace, SFMono-Regular, Menlo, monospace; color: #1d4ed8;
        background: #eff6ff; border: 1px solid #93c5fd; padding: 0 5px; }
      #te-hover.te-flip #te-hover-tag { bottom: auto; top: 100%; }
      #te-picked { outline: 2px solid #2563eb; }
      #te-picked-wrap { position: absolute; left: -2px; bottom: 100%; pointer-events: auto;
        font: 11px/1.5 ui-monospace, SFMono-Regular, Menlo, monospace; cursor: default; }
      #te-picked.te-flip-badge #te-picked-wrap { bottom: auto; top: 100%; }
      #te-picked.te-align-right #te-picked-wrap { left: auto; right: -2px; }
      #te-picked-badge { display: inline-block; white-space: nowrap; color: #fff;
        background: #2563eb; padding: 0 6px; user-select: none; }
      #te-tree { display: none; position: absolute; left: 0; top: 100%; padding-top: 2px;
        z-index: 2147483647; }
      #te-picked.te-tree-up #te-tree { top: auto; bottom: 100%; padding-top: 0; padding-bottom: 2px; }
      #te-picked.te-align-right #te-tree { left: auto; right: 0; }
      #te-picked-wrap:hover #te-tree { display: block; }
      #te-tree-grid { display: grid; grid-template-columns: auto auto auto; gap: 2px 10px;
        align-items: start; background: #1e293b; color: #e2e8f0; border: 1px solid #334155;
        border-radius: 3px; padding: 5px 8px; box-shadow: 0 4px 12px rgb(0 0 0 / 0.25);
        white-space: nowrap; }
      .te-tree-col { display: flex; flex-direction: column; gap: 2px; }
      .te-tree-head { font-size: 9px; text-transform: uppercase; letter-spacing: 0.04em;
        color: #94a3b8; padding: 0 4px 1px; }
      .te-tree-btn { display: block; text-align: left; font: inherit; line-height: inherit;
        margin: 0; box-sizing: border-box; color: #93c5fd; background: transparent; border: 0;
        border-radius: 2px; padding: 1px 4px; cursor: pointer !important; max-width: 150px;
        overflow: hidden; text-overflow: ellipsis; }
      .te-tree-btn:hover { background: #334155; color: #fff; }
      .te-tree-cur { display: block; font-weight: 700; line-height: inherit; margin: 0;
        box-sizing: border-box; color: #fff; background: #2563eb; border-radius: 2px;
        padding: 1px 4px; max-width: 150px; overflow: hidden; text-overflow: ellipsis; }
      .te-tree-none { display: block; line-height: inherit; margin: 0; box-sizing: border-box;
        color: #64748b; padding: 1px 4px; }
      html.te-inspecting, html.te-inspecting * { cursor: crosshair !important; }
      html.te-inspecting #te-picked-wrap, html.te-inspecting #te-picked-wrap * { cursor: default !important; }
      html.te-inspecting #te-picked-wrap .te-tree-btn { cursor: pointer !important; }`;
    doc.head.append(style);
    doc.documentElement.classList.add("te-inspecting");
    this.hoverBox = doc.createElement("div");
    this.hoverBox.id = "te-hover";
    this.hoverTag = doc.createElement("span");
    this.hoverTag.id = "te-hover-tag";
    this.hoverBox.append(this.hoverTag);
    this.pickedBox = doc.createElement("div");
    this.pickedBox.id = "te-picked";
    this.pickedBox.hidden = true;
    doc.body.append(this.hoverBox, this.pickedBox);

    const listeners = {
      mousemove: (e) => {
        if (e.target.closest?.("#te-picked-wrap")) {
          if (this.hovered) {
            this.hovered = null;
            this.positionOverlays();
          }
          return;
        }
        const el = this.targetOf(e);
        if (el !== this.hovered) {
          this.hovered = el;
          this.positionOverlays();
        }
      },
      mouseleave: () => {
        this.hovered = null;
        this.positionOverlays();
      },
      click: (e) => {
        if (this.passing) return;
        if (e.target.closest?.("#te-picked-wrap")) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        const el = this.targetOf(e);
        if (!el) return;
        if (e.shiftKey) this.passThrough(el);
        else this.pick(el);
      },
      // A press would start a drag, focus a field or submit on some
      // controls before the click arrives.
      mousedown: (e) => {
        if (e.target.closest?.("#te-picked-wrap")) return;
        if (!this.passing) {
          e.preventDefault();
          e.stopImmediatePropagation();
        }
      },
      submit: (e) => {
        e.preventDefault();
        e.stopImmediatePropagation();
      },
      keydown: (e) => {
        if (e.key === "Escape") this.stop();
      },
      scroll: () => this.positionOverlays(),
    };
    for (const [type, fn] of Object.entries(listeners))
      win.addEventListener(type, fn, true);
    doc.documentElement.addEventListener("mouseleave", listeners.mouseleave);
    this.listeners = listeners;
  }

  // Shift-click: the click the page would have had, without shift (a
  // shift-click on a link opens a new window). It runs inside the real
  // click, so the browser still counts it as the person's own — audio is
  // allowed to start.
  passThrough(el) {
    this.passing = true;
    try {
      el.click();
    } finally {
      this.passing = false;
    }
    this.refreshSoon();
  }

  refreshSoon() {
    clearTimeout(this.stateTimer);
    this.stateTimer = setTimeout(() => {
      if (this.on && this.picked?.isConnected)
        this.pick(this.picked, { keep: true });
    }, 120);
  }

  // When the picked element, or anything around it, changes state — a
  // data-playing attribute, an open <details> — the results follow. Style
  // attributes are left out: a playing player rewrites them many times a
  // second.
  watch(el) {
    this.observer?.disconnect();
    this.observer = new this.win.MutationObserver((records) => {
      if (records.some((r) => r.attributeName !== "style")) this.refreshSoon();
    });
    for (let a = el; a && a !== this.doc.documentElement; a = a.parentElement) {
      this.observer.observe(a, { attributes: true });
    }
  }

  teardownPage() {
    this.observer?.disconnect();
    this.observer = null;
    clearTimeout(this.stateTimer);
    if (!this.doc) return;
    try {
      for (const [type, fn] of Object.entries(this.listeners || {}))
        this.win.removeEventListener(type, fn, true);
      this.doc.documentElement.removeEventListener(
        "mouseleave",
        this.listeners?.mouseleave,
      );
      this.doc.documentElement.classList.remove("te-inspecting");
      this.doc.querySelector("style[data-theme-editor-inspect]")?.remove();
      this.hoverBox?.remove();
      this.pickedBox?.remove();
    } catch {
      // the page has gone
    }
    this.doc = this.win = this.hovered = null;
  }

  targetOf(e) {
    const el = e.target;
    if (
      !el ||
      el.nodeType !== 1 ||
      el === this.doc.documentElement ||
      el === this.doc.body
    )
      return null;
    return el;
  }

  positionOverlays() {
    if (!this.doc) return;
    const place = (box, el) => {
      if (!el || !el.isConnected) {
        box.hidden = true;
        return;
      }
      const r = el.getBoundingClientRect();
      box.hidden = false;
      box.classList.toggle("te-flip", r.top < 24);
      box.classList.toggle("te-flip-badge", r.top < 24);
      box.classList.toggle("te-tree-up", r.top > this.win.innerHeight - 180);
      box.classList.toggle("te-align-right", r.left > this.win.innerWidth / 2);
      Object.assign(box.style, {
        left: `${r.left}px`,
        top: `${r.top}px`,
        width: `${r.width}px`,
        height: `${r.height}px`,
      });
    };
    const hoverTarget = this.hovered !== this.picked ? this.hovered : null;
    if (hoverTarget && this.hoverTag) {
      this.hoverTag.textContent = this.modules.matching.describe(hoverTarget);
    }
    place(this.hoverBox, hoverTarget);
    place(this.pickedBox, this.picked);
  }

  // ── The rules ───────────────────────────────────────────────────────────

  parsed() {
    const text = this.element.cssEditor.text();
    if (!this.cache || this.cache.text !== text) {
      const { parseRules, parseSections, variableDefinitions } =
        this.modules.rules;
      const rules = parseRules(text);
      this.cache = {
        text,
        rules,
        sections: parseSections(text),
        defs: variableDefinitions(rules),
      };
    }
    return this.cache;
  }

  pick(el, { keep = false } = {}) {
    if (!el.isConnected) {
      this.picked = null;
      this.renderHint();
      return;
    }
    const { matchRules, otherStateRules, inheritedRules, parentLayoutRules } =
      this.modules.matching;
    const { rules } = this.parsed();
    const previous = keep && this.matches?.[this.index]?.ruleIndex;
    if (el !== this.picked) this.watch(el);
    this.picked = el;
    const matching = matchRules(el, rules, this.win);
    const others = otherStateRules(
      el,
      rules,
      this.win,
      new Set(matching.map((m) => m.ruleIndex)),
    );
    this.matches = [...matching, ...others].sort(
      (a, b) => a.ruleIndex - b.ruleIndex,
    );
    this.parentLayout = parentLayoutRules(el, rules, this.win);
    this.inherited = inheritedRules(el, rules, this.win);
    const again = this.matches.findIndex((m) => m.ruleIndex === previous);
    const firstActive = this.matches.findIndex((m) => m.active && !m.state);
    this.index = again >= 0 ? again : Math.max(firstActive, 0);
    this.buildPickedOverlay(el, matching.length);
    this.positionOverlays();
    this.render({ reveal: !keep });
  }

  inspectableChild(el) {
    return this.inspectableChildren(el)[0] || null;
  }

  inspectableChildren(el) {
    if (!el) return [];
    return [...el.children].filter(
      (c) =>
        c.id !== "te-hover" &&
        c.id !== "te-picked" &&
        c.tagName !== "SCRIPT" &&
        c.tagName !== "STYLE",
    );
  }

  buildPickedOverlay(el, count) {
    const { describe } = this.modules.matching;
    const doc = this.doc;
    const mk = (tag, cls, text) => {
      const node = doc.createElement(tag);
      if (cls) node.className = cls;
      if (text !== undefined) node.textContent = text;
      return node;
    };

    const wrap = mk("div");
    wrap.id = "te-picked-wrap";

    const badge = mk(
      "span",
      null,
      `${describe(el)} · ${count} ${count === 1 ? "rule" : "rules"}`,
    );
    badge.id = "te-picked-badge";

    const tree = mk("div");
    tree.id = "te-tree";
    const grid = mk("div");
    grid.id = "te-tree-grid";

    const pickBtn = (target, prefix = "") => {
      const label = describe(target);
      const btn = mk("button", "te-tree-btn", `${prefix}${label}`);
      btn.type = "button";
      btn.title = label;
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        this.pick(target);
      });
      return btn;
    };

    // Left column: Parent
    const parentCol = mk("div", "te-tree-col");
    parentCol.append(mk("span", "te-tree-head", "Parent"));
    const parent =
      el.parentElement &&
      el.parentElement !== doc.body &&
      el.parentElement !== doc.documentElement
        ? el.parentElement
        : null;
    parentCol.append(
      parent ? pickBtn(parent, "↑ ") : mk("span", "te-tree-none", "—"),
    );

    // Middle column: Selected
    const midCol = mk("div", "te-tree-col");
    midCol.append(mk("span", "te-tree-head", "Selected"));
    const cur = mk("span", "te-tree-cur", describe(el));
    cur.title = describe(el);
    midCol.append(cur);

    // Right column: Distinct direct children (growing downward)
    const childCol = mk("div", "te-tree-col");
    childCol.append(mk("span", "te-tree-head", "Children"));
    const allChildren = this.inspectableChildren(el);
    if (allChildren.length) {
      const seen = new Set();
      const uniqueChildren = [];
      for (const c of allChildren) {
        const d = describe(c);
        if (seen.has(d)) continue;
        seen.add(d);
        uniqueChildren.push(c);
      }
      const maxChildren = 6;
      uniqueChildren
        .slice(0, maxChildren)
        .forEach((c) => childCol.append(pickBtn(c, "↳ ")));
      if (uniqueChildren.length > maxChildren) {
        childCol.append(
          mk("span", "te-tree-none", `+${uniqueChildren.length - maxChildren} more`),
        );
      }
    } else {
      childCol.append(mk("span", "te-tree-none", "—"));
    }

    grid.append(parentCol, midCol, childCol);
    tree.append(grid);
    wrap.append(badge, tree);
    this.pickedBox.replaceChildren(wrap);
  }

  prev() {
    if (!this.matches?.length) return;
    this.index = (this.index - 1 + this.matches.length) % this.matches.length;
    this.render({ reveal: true });
  }

  next() {
    if (!this.matches?.length) return;
    this.index = (this.index + 1) % this.matches.length;
    this.render({ reveal: true });
  }

  goTo(i) {
    this.index = i;
    this.render({ reveal: true });
  }

  // ── The panel ───────────────────────────────────────────────────────────

  renderHint() {
    this.panelTarget.replaceChildren(
      h(
        "div",
        { class: "te-inspect-header" },
        h(
          "p",
          { class: "te-inspect-hint" },
          h("span", { class: "te-inspect-label" }, "Inspecting"),
          " Click any element in the preview to see the CSS rules that apply to it. Hold Shift while clicking to use the page normally. Press Escape or click INSPECTING to exit.",
        ),
      ),
    );
  }

  render({ reveal }) {
    const { rules } = this.parsed();
    const editor = this.element.cssEditor;
    const doc = editor.view.state.doc;
    const line = (pos) => doc.lineAt(Math.min(pos, doc.length)).number;
    const { describe } = this.modules.matching;
    const el = this.picked;

    // Where the element sits: up to four ancestors above it, each clickable.
    const chain = [];
    for (
      let a = el;
      a && a !== this.doc.body && a !== this.doc.documentElement;
      a = a.parentElement
    )
      chain.unshift(a);
    const shown = chain.slice(-5);
    const crumbs = h(
      "div",
      { class: "te-inspect-crumbs" },
      h("span", { class: "te-inspect-label" }, "Inspecting"),
    );
    if (chain.length > shown.length)
      crumbs.append(h("span", { class: "te-crumb-more" }, "…"));
    shown.forEach((a, i) => {
      if (i) crumbs.append(h("span", { class: "te-crumb-sep" }, "›"));
      const b = h("button", { type: "button", class: "te-crumb" }, describe(a));
      if (a === el) b.setAttribute("aria-current", "true");
      else b.addEventListener("click", () => this.pick(a));
      crumbs.append(b);
    });

    // Direct child elements (Option 2): let you step DOWN from a container
    // like .site-sidebar into .collection-menu without pixel-hunting.
    const directChildren = this.inspectableChildren(el);
    if (directChildren.length) {
      const seenDesc = new Set();
      const picked = [];
      for (const c of directChildren) {
        const d = describe(c);
        if (seenDesc.has(d)) continue;
        seenDesc.add(d);
        picked.push(c);
        if (picked.length === 3) break;
      }
      crumbs.append(h("span", { class: "te-crumb-sep" }, "›"));
      picked.forEach((c, i) => {
        if (i) crumbs.append(h("span", { class: "te-crumb-sep" }, "·"));
        const b = h(
          "button",
          { type: "button", class: "te-crumb te-crumb-child" },
          describe(c),
        );
        b.addEventListener("click", () => this.pick(c));
        crumbs.append(b);
      });
    }

    const count = this.matches.length;
    const states = this.matches.filter((m) => m.state).length;
    const nav = h("div", { class: "te-inspect-nav" });
    if (count) {
      const prev = h(
        "button",
        { type: "button", class: "te-small-button" },
        "‹ Prev",
      );
      const next = h(
        "button",
        { type: "button", class: "te-small-button" },
        "Next ›",
      );
      prev.addEventListener("click", () => this.prev());
      next.addEventListener("click", () => this.next());
      nav.append(
        h(
          "strong",
          {},
          `${this.index + 1} of ${count} ${count === 1 ? "rule" : "rules"}`,
        ),
        prev,
        next,
        h(
          "span",
          { class: "te-inspect-note" },
          "in file order · grey: @media condition doesn't match this preview" +
            (states
              ? ` · purple: ${states} for another state (Shift-click the page to trigger it)`
              : ""),
        ),
      );
    } else {
      nav.append(
        h(
          "span",
          { class: "te-inspect-note" },
          `No rule in this theme targets ${describe(el)} directly. Inherited styles are below.`,
        ),
      );
    }

    const list = h("ol", { class: "te-inspect-rules" });
    this.matches.forEach((m, i) => {
      const rule = rules[m.ruleIndex];
      const where = rule.context
        .map((c) => `@${c.kind} ${c.query}`)
        .join(" · ");
      const note = [m.label, where].filter(Boolean).join(" · ");
      const row = h(
        "li",
        {},
        h(
          "button",
          { type: "button" },
          h("span", { class: "te-line" }, String(line(rule.from))),
          h("span", { class: "te-selector" }, m.selector.text),
          h("span", { class: "te-note" }, note),
        ),
      );
      if (i === this.index) row.dataset.current = "";
      if (!m.active) row.dataset.inactive = "";
      if (m.state) row.dataset.state = "";
      row.querySelector("button").addEventListener("click", () => this.goTo(i));
      list.append(row);
    });

    const header = h("div", { class: "te-inspect-header" }, crumbs, nav);
    const body = h("div", { class: "te-inspect-body" });

    if (count) body.append(list);

    // The variables the current rule uses, each a link to where it's set.
    const current = this.matches[this.index];
    if (current) {
      const chips = this.variableChips(rules[current.ruleIndex].decls, line);
      if (chips.length)
        body.append(
          h(
            "div",
            { class: "te-inspect-row te-inspect-vars" },
            h("span", { class: "te-inspect-label" }, "Variables"),
            ...chips,
          ),
        );
    }

    const buildAncestorGroup = (heading, entries) => {
      if (!entries?.length) return null;
      const group = h(
        "div",
        { class: "te-inspect-group" },
        h("div", { class: "te-inspect-group-head" }, heading),
      );
      for (const item of entries) {
        const rule = rules[item.ruleIndex];
        const row = h(
          "div",
          { class: "te-inspect-row" },
          h(
            "button",
            { type: "button", class: "te-crumb" },
            describe(item.element),
          ),
          h(
            "button",
            { type: "button", class: "te-line te-link" },
            String(line(rule.from)),
          ),
        );
        row.children[0].addEventListener("click", () => this.pick(item.element));
        row.children[1].addEventListener("click", () =>
          editor.reveal(rule.from, rule.from),
        );
        for (const d of item.decls)
          row.append(h("code", {}, `${d.prop}: ${d.value}`));
        row.append(...this.variableChips(item.decls, line));
        group.append(row);
      }
      return group;
    };

    // Spacing & layout from immediate parent containers (e.g. gap on
    // ul.collection-menu when you clicked an <a> inside it).
    const layoutGroup = buildAncestorGroup("Layout on parent", this.parentLayout);
    if (layoutGroup) body.append(layoutGroup);

    // Inherited: what the element takes from the elements around it.
    const inheritedGroup = buildAncestorGroup("Inherited from", this.inherited);
    if (inheritedGroup) body.append(inheritedGroup);

    if (body.childElementCount) {
      this.panelTarget.replaceChildren(header, body);
    } else {
      this.panelTarget.replaceChildren(header);
    }
    this.panelTarget
      .querySelector("[data-current]")
      ?.scrollIntoView({ block: "nearest" });

    editor.setInspectRanges(
      this.matches.map((m, i) => ({
        from: rules[m.ruleIndex].from,
        to: rules[m.ruleIndex].to,
        kind:
          i === this.index
            ? "current"
            : !m.active
              ? "dim"
              : m.state
                ? "state"
                : "match",
      })),
    );
    if (reveal && current)
      editor.reveal(
        rules[current.ruleIndex].from,
        rules[current.ruleIndex].from,
      );
  }

  // "--font-mono → THEME VARIABLES, line 38", for each variable the
  // declarations use that the theme sets somewhere.
  variableChips(decls, line) {
    const { variablesIn, sectionAt } = this.modules.rules;
    const { defs, sections } = this.parsed();
    const editor = this.element.cssEditor;
    const seen = new Set();
    const chips = [];
    for (const d of decls) {
      for (const name of variablesIn(d.value)) {
        if (seen.has(name)) continue;
        seen.add(name);
        const def = defs.get(name)?.[0];
        if (!def) continue;
        const { section } = sectionAt(sections, def.from);
        const chip = h(
          "button",
          { type: "button", class: "te-var" },
          `${name} → ${section ? `${section.name}, ` : ""}line ${line(def.from)}`,
        );
        chip.addEventListener("click", () => {
          editor.reveal(def.from, def.from + name.length, { select: true });
          editor.view.focus();
        });
        chips.push(chip);
      }
    }
    return chips;
  }
}

// A small element builder for the panel: h("span", { class: "x" }, "text", child)
function h(tag, attrs = {}, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v);
  el.append(...children);
  return el;
}
