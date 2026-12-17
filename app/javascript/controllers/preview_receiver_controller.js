import { Controller } from "@hotwired/stimulus";

// Runs in the PREVIEW tab — a separate window from the editor — and updates it
// in place from messages the editor sends over a BroadcastChannel:
//
//   "render"  — the editor rendered the current (unsaved) content server-side
//               and sent the resulting <main> HTML. Swap it in without a reload,
//               preserving scroll, and reveal the edited block if it happens to
//               be off-screen.
//   "refresh" — full reload (used by the theme editor: a CSS change needs the
//               stylesheet re-fetched), preserving scroll across the reload.
//
// Attached to <main> only when @preview_mode is set (see layouts/site.html.erb).
export default class extends Controller {
  static values = { id: String };

  connect() {
    // Naming the window lets the editor's Preview action (a POST form targeting
    // this name) reuse this tab instead of opening a new one.
    window.name = this.idValue;

    // Intercept same-page hash links (e.g. footnote #fn:1 / #fnref:1) so Turbo
    // never turns them into a GET /preview#fn:1 that wipes unsaved edits.
    this.boundHashClick = (event) => this.handleHashClick(event);
    this.element.addEventListener("click", this.boundHashClick);

    // Save scroll position before any full reload (e.g. clicking the Preview
    // button again) so the tab stays where the writer was reading.
    this.boundSaveScroll = () => {
      try {
        sessionStorage.setItem("previewScrollPosition", String(window.scrollY));
      } catch (_e) {}
    };
    window.addEventListener("pagehide", this.boundSaveScroll);

    this.channel = new BroadcastChannel(`preview-${this.idValue}`);
    this.channel.onmessage = (event) => this.handleMessage(event);

    // Announce we're ready so the editor (theme OR content) knows this preview
    // tab is open and immediately pushes the current unsaved state.
    this.channel.postMessage({ action: "preview-ready" });

    // Restore scroll position after a refresh-triggered reload.
    const savedScroll = sessionStorage.getItem("previewScrollPosition");
    if (savedScroll !== null) {
      window.scrollTo(0, parseInt(savedScroll, 10));
      sessionStorage.removeItem("previewScrollPosition");
    }
  }

  disconnect() {
    if (this.boundHashClick) {
      this.element.removeEventListener("click", this.boundHashClick);
    }
    if (this.boundSaveScroll) {
      window.removeEventListener("pagehide", this.boundSaveScroll);
    }
    if (this.channel) this.channel.close();
  }

  handleHashClick(event) {
    const link = event.target.closest('a[href^="#"]');
    if (!link) return;

    const rawId = link.getAttribute("href").slice(1);
    if (!rawId) return;

    let id = rawId;
    try {
      id = decodeURIComponent(rawId);
    } catch (_e) {
      // Keep rawId if malformed percent-encoding.
    }

    const target = document.getElementById(id);
    if (!target) return;

    event.preventDefault();
    event.stopPropagation();
    target.scrollIntoView({ behavior: "smooth", block: "center" });
    history.replaceState(null, "", `#${rawId}`);
  }

  handleMessage(event) {
    const data = event.data || {};

    if (data.action === "ping") {
      this.channel.postMessage({ action: "preview-ready" });
      return;
    }

    if (data.action === "render" && typeof data.html === "string") {
      this.render(data.html);
      return;
    }

    if (data.action === "css" && typeof data.css === "string") {
      this.applyCss(data.css);
      return;
    }

    if (data.action === "refresh") {
      sessionStorage.setItem("previewScrollPosition", window.scrollY);
      window.location.reload();
    }
  }

  // Live theme preview: replace the file-based theme stylesheet with the
  // editor's unsaved CSS. On the first update we disable the <link> so the
  // injected <style> alone governs the cascade; later updates just rewrite
  // its text — no reload, scroll preserved. A save triggers a full "refresh"
  // reload, which drops this <style> and re-fetches the saved file.
  applyCss(css) {
    if (!this.liveThemeStyle) {
      document
        .querySelectorAll('link[rel="stylesheet"][href*="/theme/"]')
        .forEach((link) => { link.disabled = true; });
      this.liveThemeStyle = document.createElement("style");
      this.liveThemeStyle.setAttribute("data-live-theme", "");
      document.head.appendChild(this.liveThemeStyle);
    }
    this.liveThemeStyle.textContent = css;
  }

  render(html) {
    const main = this.element;

    // Diff against the previous *raw* server HTML (not the live DOM), because
    // Stimulus controllers and site JS mutate attributes on the live DOM (e.g.
    // footnote tooltips, audio players, subscribe links). Also strip per-request
    // CSRF tokens before diffing so a form near the top of the page doesn't
    // look "changed" on every keystroke and yank scroll back up.
    const staged = document.createElement("main");
    staged.innerHTML = html;
    this.stripVolatileTokens(staged);
    const prevRaw = this.lastRawMain;
    this.lastRawMain = staged;

    const path = prevRaw ? this.firstChangedPath(prevRaw, staged) : null;

    const y = window.scrollY;
    main.innerHTML = html;
    window.scrollTo(0, y);

    // Only auto-scroll on subsequent diffs when a specific changed block was
    // found and is outside (or clipped to a sliver at the edge of) the preview
    // window's own viewport.
    if (!path || path.length === 0) return;

    let el = main;
    for (const idx of path) {
      const next = el.children[idx];
      if (!next) break;
      el = next;
    }
    if (el && el !== main) {
      const rect = el.getBoundingClientRect();
      const vh = window.innerHeight;
      const edgeMargin = Math.min(48, Math.floor(vh * 0.1));
      const inView =
        rect.bottom > edgeMargin && rect.top < vh - edgeMargin;
      if (!inView) {
        el.scrollIntoView({ behavior: "instant", block: "center" });
      }
    }
  }

  stripVolatileTokens(root) {
    root
      .querySelectorAll('input[name="authenticity_token"]')
      .forEach((input) => input.setAttribute("value", ""));
  }

  // Descend in lock-step through matching children until the tree structure
  // diverges, returning the index path to the innermost changed node. The page
  // wraps content in a single <article>, so a shallow child diff is useless.
  firstChangedPath(oldEl, newEl) {
    const path = [];
    let a = oldEl;
    let b = newEl;
    while (true) {
      const ac = a.children;
      const bc = b.children;
      if (ac.length !== bc.length) {
        // A block was added/removed: reveal the first divergent child (clamped
        // to newEl's children so deleting the last block targets its neighbor).
        const n = Math.max(ac.length, bc.length);
        for (let i = 0; i < n; i++) {
          const av = ac[i] && ac[i].outerHTML;
          const bv = bc[i] && bc[i].outerHTML;
          if (av !== bv) {
            if (bc.length > 0) path.push(Math.min(i, bc.length - 1));
            break;
          }
        }
        break;
      }
      let idx = -1;
      for (let i = 0; i < bc.length; i++) {
        if (ac[i].outerHTML !== bc[i].outerHTML) {
          idx = i;
          break;
        }
      }
      if (idx === -1) break; // structurally identical, text-only change
      path.push(idx);
      a = ac[idx];
      b = bc[idx];
    }
    return path;
  }
}
