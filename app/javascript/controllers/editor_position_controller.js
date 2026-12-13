import { Controller } from "@hotwired/stimulus";

// Remembers where you left off in the editor (cursor and/or scroll position),
// working with both CodeMirror 6 (Live/Source) and the plain textarea.
//
// Two stores:
//   - sessionStorage (one-shot on Save submit): always preserves exact cursor
//     and scroll across a Save reload, even when remember_position is "off".
//   - localStorage (per pathname, capped at MAX_ENTRIES): restores your place
//     when reopening a document later according to `editor.remember_position`
//     ("cursor" | "scroll" | "off").
const STORAGE_KEY = "roe-editor-positions";
const SAVE_PREFIX = "roe-editor-save-pos:";
const MAX_ENTRIES = 100;
const DEBOUNCE_MS = 300;

export default class extends Controller {
  static values = {
    mode: { type: String, default: "cursor" }, // cursor | scroll | off
    editorMode: { type: String, default: "textarea" }, // live | source | textarea
  };

  connect() {
    this.restored = false;
    this.leaving = false;
    this.userMoved = false;
    this.programmaticScroll = false;
    this.saveTimer = null;
    this.lastSnap = null;
    this.retryTimers = [];
    this.pathKey = window.location.pathname;

    this.onActivity = () => {
      if (this.programmaticScroll) return;
      if (this.restored) {
        this.userMoved = true;
        // Capture immediately so even a browser Back / Turbo disconnect
        // before the debounce fires still has the real scroll position
        // (before Turbo resets window.scrollY to 0).
        this.lastSnap = this.snapshot();
      }
      this.scheduleSave();
    };
    this.onLeave = () => {
      if (this.leaving) return;
      this.saveNow();
      this.leaving = true;
    };
    this.onVisibilityChange = () => {
      if (document.hidden) this.saveNow();
    };
    this.onSubmit = () => this.saveForReload();

    window.addEventListener("scroll", this.onActivity, { passive: true });
    window.addEventListener("pagehide", this.onLeave);
    window.addEventListener("beforeunload", this.onLeave);
    document.addEventListener("turbo:before-visit", this.onLeave);
    document.addEventListener("turbo:before-cache", this.onLeave);
    document.addEventListener("visibilitychange", this.onVisibilityChange);
    this.element.addEventListener("keyup", this.onActivity);
    this.element.addEventListener("mouseup", this.onActivity);

    const form = this.textarea?.closest("form");
    if (form) {
      this.form = form;
      this.form.addEventListener("submit", this.onSubmit);
    }

    // Plain textarea doesn't wait for CodeMirror; if CodeMirror already
    // mounted before connect(), restore right away too.
    if (this.editorModeValue === "textarea" || this.textarea?.roeEditor) {
      requestAnimationFrame(() => this.restore());
    }
  }

  disconnect() {
    const hadPendingSave = this.saveTimer !== null;
    clearTimeout(this.saveTimer);
    this.saveTimer = null;
    this.clearRetries();
    // On browser Back (popstate), turbo:before-visit doesn't fire and Turbo
    // resets window.scrollY to 0 before disconnect(). Flush the last snapshot
    // captured while the user was still on the page if a save was pending.
    if (hadPendingSave && !this.leaving && this.lastSnap) {
      this.writeSnapshot(this.lastSnap);
    }
    window.removeEventListener("scroll", this.onActivity);
    window.removeEventListener("pagehide", this.onLeave);
    window.removeEventListener("beforeunload", this.onLeave);
    document.removeEventListener("turbo:before-visit", this.onLeave);
    document.removeEventListener("turbo:before-cache", this.onLeave);
    document.removeEventListener("visibilitychange", this.onVisibilityChange);
    this.element.removeEventListener("keyup", this.onActivity);
    this.element.removeEventListener("mouseup", this.onActivity);
    if (this.form) {
      this.form.removeEventListener("submit", this.onSubmit);
      this.form = null;
    }
  }

  clearRetries() {
    this.retryTimers.forEach((id) => clearTimeout(id));
    this.retryTimers = [];
  }

  // Dispatched by markdown_editor_controller right after CodeMirror mounts.
  onEditorReady() {
    requestAnimationFrame(() => this.restore());
  }

  get textarea() {
    return this.element.querySelector("#content-textarea");
  }

  // Bottom edge of the sticky editor toolbar in viewport pixels, so the top
  // visible line is measured (and restored) clear of the toolbar.
  viewportAnchorY() {
    const toolbar = this.element.querySelector('[data-controller~="sticky-toolbar"]');
    if (!toolbar) return 80;
    const rect = toolbar.getBoundingClientRect();
    return rect.bottom > 0 && rect.bottom < window.innerHeight / 2 ? Math.round(rect.bottom) : 0;
  }

  // ── Capture ─────────────────────────────────────────────────────────────

  snapshot() {
    const ta = this.textarea;
    if (!ta) return null;

    const cm = ta.roeEditor?.view;
    const pos = cm ? cm.state.selection.main.head : (ta.selectionStart || 0);
    const scrollY = Math.round(window.scrollY || 0);
    let topPos = null;
    let topOffset = 0;

    if (cm && scrollY > 0) {
      // Measure relative to the top edge of the viewport (y = 0) instead of
      // the sticky toolbar's bottom edge: the toolbar collapses when scrolling
      // down and starts expanded on reload, which previously shifted scroll
      // restore upward on every reload.
      const contentTop = cm.contentDOM.getBoundingClientRect().top;
      const relY = -contentTop;
      if (relY > 0) {
        const block = cm.lineBlockAtHeight(relY);
        topPos = block.from;
        topOffset = Math.max(0, Math.round(relY - block.top));
      }
    }

    return { pos, topPos, topOffset, scrollY, t: Date.now() };
  }

  scheduleSave() {
    clearTimeout(this.saveTimer);
    this.saveTimer = setTimeout(() => {
      this.saveTimer = null;
      this.saveNow();
    }, DEBOUNCE_MS);
  }

  saveNow() {
    if (!this.restored || this.leaving) return;
    const snap = this.snapshot();
    if (!snap) return;

    this.lastSnap = snap;
    this.writeSnapshot(snap);
  }

  writeSnapshot(snap) {
    try {
      const map = this.readMap();
      map[this.pathKey] = snap;
      this.writeMap(map);
    } catch {
      // Storage full or disabled — ignore quietly.
    }
  }

  saveForReload() {
    const snap = this.snapshot();
    if (!snap) return;

    try {
      sessionStorage.setItem(`${SAVE_PREFIX}${this.pathKey}`, JSON.stringify(snap));
    } catch {
      // Ignore quietly.
    }
    this.saveNow();
  }

  // ── Restore ─────────────────────────────────────────────────────────────

  restore() {
    if (this.restored) return;
    this.restored = true;

    const ta = this.textarea;
    if (!ta) return;

    // 1. Save-reload always restores exact cursor + scroll so saving never jumps.
    const reloadSnap = this.consumeReloadSnapshot();
    if (reloadSnap) {
      this.applyCursor(ta, reloadSnap.pos, { focus: true, scrollToCursor: false });
      this.restoreScroll(ta, reloadSnap);
      return;
    }

    // 2. Reopening a document later respects editor.remember_position.
    if (this.modeValue === "off") return;

    const saved = this.readMap()[this.pathKey];
    if (!saved) return;

    if (this.modeValue === "scroll") {
      this.restoreScroll(ta, saved);
      return;
    }

    // Default: "cursor" — put the caret back where you were editing and
    // bring that line cleanly into view.
    if (saved.pos > 0) {
      this.applyCursor(ta, saved.pos, { focus: true, scrollToCursor: true, fallbackScrollY: saved.scrollY });
    } else {
      this.restoreScroll(ta, saved);
    }
  }

  restoreScroll(ta, saved) {
    const cm = ta.roeEditor?.view;
    if (cm && saved.topPos !== null && saved.topPos !== undefined) {
      this.scrollToDocPos(cm, saved.topPos, {
        anchorY: 0,
        extraOffset: saved.topOffset || 0,
        fallbackScrollY: saved.scrollY || 0,
        useBlockTop: true,
      });
    } else if (saved.scrollY > 0) {
      this.scrollToPosition(saved.scrollY);
    }
  }

  // Scroll the window so character offset `docPos` sits at `anchorY` in the
  // viewport (minus `extraOffset` pixels into that line). Works in both Live
  // and Source modes regardless of images or preview blocks changing height
  // above the target line.
  scrollToDocPos(cm, docPos, { anchorY, extraOffset = 0, fallbackScrollY = 0, useBlockTop = false }) {
    const clamped = Math.max(0, Math.min(docPos, cm.state.doc.length));
    const jump = () => {
      if (this.userMoved) return;
      const targetAnchor = typeof anchorY === "function" ? anchorY() : anchorY;
      let nextY = null;
      if (useBlockTop) {
        // Exact inverse of snapshot(): lineBlockAt().top matches lineBlockAtHeight().top
        // with zero glyph-padding drift.
        const block = cm.lineBlockAt(clamped);
        const contentTop = cm.contentDOM.getBoundingClientRect().top + window.scrollY;
        nextY = Math.max(0, Math.round(contentTop + block.top - targetAnchor + extraOffset));
      } else {
        const coords = cm.coordsAtPos(clamped);
        if (coords) {
          nextY = Math.max(0, Math.round(window.scrollY + coords.top - targetAnchor + extraOffset));
        } else {
          const block = cm.lineBlockAt(clamped);
          const contentTop = cm.contentDOM.getBoundingClientRect().top + window.scrollY;
          nextY = Math.max(0, Math.round(contentTop + block.top - targetAnchor + extraOffset));
        }
      }
      if (nextY === null && fallbackScrollY > 0) nextY = fallbackScrollY;
      if (nextY !== null && Math.abs((window.scrollY || 0) - nextY) > 1) {
        this.programmaticScroll = true;
        window.scrollTo(0, nextY);
        cm.requestMeasure();
        requestAnimationFrame(() => { this.programmaticScroll = false; });
      }
    };

    jump();
    // Re-align after CodeMirror measures the newly-visible lines, and again
    // once async images or live-preview blocks finish laying out.
    this.clearRetries();
    requestAnimationFrame(jump);
    [150, 450].forEach((ms) => {
      this.retryTimers.push(setTimeout(jump, ms));
    });
  }

  scrollToPosition(y) {
    this.programmaticScroll = true;
    window.scrollTo(0, y);
    requestAnimationFrame(() => { this.programmaticScroll = false; });

    this.clearRetries();
    [150, 450].forEach((ms) => {
      this.retryTimers.push(
        setTimeout(() => {
          if (!this.userMoved && Math.abs((window.scrollY || 0) - y) > 20) {
            this.programmaticScroll = true;
            window.scrollTo(0, y);
            requestAnimationFrame(() => { this.programmaticScroll = false; });
          }
        }, ms),
      );
    });
  }

  applyCursor(ta, pos, { focus = true, scrollToCursor = false, fallbackScrollY = 0 } = {}) {
    const cm = ta.roeEditor?.view;
    if (cm) {
      const clamped = Math.max(0, Math.min(pos, cm.state.doc.length));
      this.programmaticScroll = true;
      cm.dispatch({ selection: { anchor: clamped } });
      if (focus) cm.contentDOM.focus({ preventScroll: true });
      requestAnimationFrame(() => { this.programmaticScroll = false; });
      if (scrollToCursor) {
        this.scrollToDocPos(cm, clamped, {
          anchorY: () => Math.max(this.viewportAnchorY() + 40, Math.round(window.innerHeight / 3)),
          fallbackScrollY,
        });
      }
      return;
    }

    const clamped = Math.max(0, Math.min(pos, ta.value.length));
    ta.setSelectionRange(clamped, clamped);
    if (focus) ta.focus({ preventScroll: true });
    if (scrollToCursor && fallbackScrollY > 0) {
      this.scrollToPosition(fallbackScrollY);
    }
  }

  // ── Storage helpers ─────────────────────────────────────────────────────

  consumeReloadSnapshot() {
    try {
      const key = `${SAVE_PREFIX}${this.pathKey}`;
      const raw = sessionStorage.getItem(key);
      if (!raw) return null;
      sessionStorage.removeItem(key);
      return JSON.parse(raw);
    } catch {
      return null;
    }
  }

  readMap() {
    try {
      const parsed = JSON.parse(localStorage.getItem(STORAGE_KEY) || "{}");
      return parsed && typeof parsed === "object" ? parsed : {};
    } catch {
      return {};
    }
  }

  writeMap(map) {
    const entries = Object.entries(map);
    if (entries.length > MAX_ENTRIES) {
      entries.sort((a, b) => (b[1]?.t || 0) - (a[1]?.t || 0));
      map = Object.fromEntries(entries.slice(0, MAX_ENTRIES));
    }
    localStorage.setItem(STORAGE_KEY, JSON.stringify(map));
  }
}
