import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = [
    "search",
    "item",
    "count",
    "totalDisplay",
    "tab",
    "sortFilter",
    "grid",
    "paidToggle",
    "lifetimeToggle",
    "freeToggle",
    "audienceNote",
    "resultsFrame",
    "serverCount",
  ];
  static values = { total: Number, serverMode: Boolean };

  connect() {
    // Load state from URL params or localStorage (in server mode the URL is
    // authoritative so stale localStorage doesn't disagree with the page).
    const params = new URLSearchParams(window.location.search);
    const type = this.serverModeValue
      ? params.get("type") || "all"
      : params.get("type") || localStorage.getItem("media_filter_type") || "all";
    const sort = this.serverModeValue
      ? params.get("sort") || "date-desc"
      : params.get("sort") ||
        localStorage.getItem("media_filter_sort") ||
        "date-desc";
    const search = params.get("q") || "";

    // Set initial values
    this.currentType = type;
    this.currentSort = sort;

    // Update UI to match state
    this.setActiveTab(type);
    this.sortFilterTarget.value = sort;
    this.searchTarget.value = search;

    if (this.serverModeValue) {
      this.updateAudienceNote();
      if (this.hasResultsFrameTarget) {
        this._onFrameLoad = () => this.syncServerCount();
        this.resultsFrameTarget.addEventListener("turbo:frame-load", this._onFrameLoad);
      }
    } else {
      // Apply filters
      this.applyFilters();
    }
  }

  disconnect() {
    clearTimeout(this.searchTimer);
    if (this.hasResultsFrameTarget && this._onFrameLoad) {
      this.resultsFrameTarget.removeEventListener("turbo:frame-load", this._onFrameLoad);
    }
  }

  syncServerCount() {
    if (!this.hasServerCountTarget || !this.hasCountTarget) return;
    this.countTarget.textContent = this.serverCountTarget.dataset.range;
    if (this.hasTotalDisplayTarget) {
      this.totalDisplayTarget.textContent = this.serverCountTarget.dataset.total;
    }
    this.updateAudienceNote();
  }

  filterByType(event) {
    this.currentType = event.currentTarget.dataset.type;
    this.setActiveTab(this.currentType);
    if (this.serverModeValue) {
      this.visitServerFiltered();
      return;
    }
    this.saveState();
    this.updateURL();
    this.applyFilters();
  }

  sortBy(event) {
    this.currentSort = event.target.value;
    if (this.serverModeValue) {
      this.visitServerFiltered();
      return;
    }
    this.saveState();
    this.updateURL();
    this.applyFilters();
  }

  filterByAudience() {
    if (this.serverModeValue) {
      this.visitServerFiltered();
      return;
    }
    this.applyFilters();
  }

  // Two predicates, not a union:
  //   neither → everything
  //   one     → files with that audience
  //   both    → files that are somehow both, i.e. referenced by paid content
  //             but resolved free because something public uses them too
  //
  // A file's audience is single-valued, so "both" can't mean an intersection
  // of the column. It means the mixed flag, which is the case worth finding —
  // a file you meant to protect that's public because of another reference.
  matchesAudience(item) {
    const paid = this.hasPaidToggleTarget && this.paidToggleTarget.checked;
    const lifetime =
      this.hasLifetimeToggleTarget && this.lifetimeToggleTarget.checked;
    const free = this.hasFreeToggleTarget && this.freeToggleTarget.checked;

    const selected = [];
    if (paid) selected.push("paid");
    if (lifetime) selected.push("lifetime");
    if (free) selected.push("free");

    if (selected.length === 0) return true;
    if (selected.length === 1) return item.dataset.audience === selected[0];

    // Multiple selected: file must be referenced by every selected tier.
    if (paid && item.dataset.hasPaidRef !== "true") return false;
    if (lifetime && item.dataset.hasLifetimeRef !== "true") return false;
    if (free && item.dataset.audience !== "free") return false;
    return true;
  }

  // Says what the current toggle state actually means, so multiple checked
  // showing fewer results than one checked reads as intended rather than as a bug.
  updateAudienceNote() {
    if (!this.hasAudienceNoteTarget) return;

    const paid = this.hasPaidToggleTarget && this.paidToggleTarget.checked;
    const lifetime =
      this.hasLifetimeToggleTarget && this.lifetimeToggleTarget.checked;
    const free = this.hasFreeToggleTarget && this.freeToggleTarget.checked;

    const selected = [];
    if (paid) selected.push("paid");
    if (lifetime) selected.push("lifetime");
    if (free) selected.push("free");

    let note = "";
    if (selected.length > 1) {
      note = ` used by ${selected.join(" and ")} content`;
    } else if (paid) {
      note = " protected from the public";
    } else if (lifetime) {
      note = " protected for lifetime members";
    } else if (free) {
      note = " readable by anyone";
    }

    this.audienceNoteTarget.textContent = note;
  }

  filterBySearch(event) {
    if (this.serverModeValue) {
      clearTimeout(this.searchTimer);
      this.searchTimer = setTimeout(() => this.visitServerFiltered(), 250);
      return;
    }
    this.updateURL();
    this.applyFilters();
  }

  visitServerFiltered() {
    const params = new URLSearchParams();
    if (this.currentType !== "all") params.set("type", this.currentType);
    if (this.currentSort !== "date-desc") params.set("sort", this.currentSort);

    const query = this.searchTarget.value.trim();
    if (query) params.set("q", query);

    if (this.hasPaidToggleTarget && this.paidToggleTarget.checked) {
      params.set("paid", "1");
    }
    if (this.hasLifetimeToggleTarget && this.lifetimeToggleTarget.checked) {
      params.set("lifetime", "1");
    }
    if (this.hasFreeToggleTarget && this.freeToggleTarget.checked) {
      params.set("free", "1");
    }

    const url = params.toString()
      ? `${window.location.pathname}?${params.toString()}`
      : window.location.pathname;

    this.updateAudienceNote();
    window.history.replaceState({}, "", url);

    if (this.hasResultsFrameTarget) {
      this.resultsFrameTarget.src = url;
    } else if (window.Turbo) {
      window.Turbo.visit(url, { action: "replace" });
    } else {
      window.location.assign(url);
    }
  }

  applyFilters() {
    const query = this.searchTarget.value.toLowerCase().trim();
    let visibleItems = [];

    this.itemTargets.forEach((item) => {
      let matches = true;

      // Filter by type, unused, or global (referenced by a config file) status
      if (this.currentType === "unused") {
        matches = item.dataset.hasReferences === "false";
      } else if (this.currentType === "global") {
        matches = item.dataset.usageGlobal === "true";
      } else if (this.currentType !== "all") {
        matches = item.dataset.mediaType === this.currentType;
      }

      // Filter by search query
      if (query && !item.dataset.searchable.includes(query)) {
        matches = false;
      }

      if (matches && !this.matchesAudience(item)) {
        matches = false;
      }

      if (matches) {
        item.style.display = "";
        visibleItems.push(item);
      } else {
        item.style.display = "none";
      }
    });

    this.sortItems(visibleItems);
    this.countTarget.textContent = visibleItems.length;
    this.updateAudienceNote();
  }

  sortItems(items) {
    const [field, direction] = this.currentSort.split("-");

    items.sort((a, b) => {
      let aVal, bVal;

      switch (field) {
        case "date":
          aVal = parseInt(a.dataset.uploadedAt) || 0;
          bVal = parseInt(b.dataset.uploadedAt) || 0;
          break;
        case "name":
          aVal = a.dataset.filename;
          bVal = b.dataset.filename;
          break;
        case "size":
          aVal = parseInt(a.dataset.fileSize) || 0;
          bVal = parseInt(b.dataset.fileSize) || 0;
          break;
      }

      if (aVal < bVal) return direction === "asc" ? -1 : 1;
      if (aVal > bVal) return direction === "asc" ? 1 : -1;
      return 0;
    });

    // Reorder DOM elements
    items.forEach((item) => this.gridTarget.appendChild(item));
  }

  setActiveTab(type) {
    this.tabTargets.forEach((tab) => {
      if (tab.dataset.type === type) {
        tab.classList.remove(
          "border-transparent",
          "text-gray-500",
          "hover:border-gray-300",
          "hover:text-gray-700",
        );
        tab.classList.add("bg-blue-100", "border-blue-600", "text-blue-600");
      } else {
        tab.classList.add(
          "border-transparent",
          "text-gray-500",
          "hover:border-gray-300",
          "hover:text-gray-700",
        );
        tab.classList.remove("bg-blue-100", "border-blue-600", "text-blue-600");
      }
    });
  }

  saveState() {
    localStorage.setItem("media_filter_type", this.currentType);
    localStorage.setItem("media_filter_sort", this.currentSort);
  }

  updateURL() {
    const params = new URLSearchParams();

    if (this.currentType !== "all") params.set("type", this.currentType);
    if (this.currentSort !== "date-desc") params.set("sort", this.currentSort);

    const query = this.searchTarget.value.trim();
    if (query) params.set("q", query);

    const newURL = params.toString()
      ? `${window.location.pathname}?${params.toString()}`
      : window.location.pathname;

    window.history.replaceState({}, "", newURL);
  }
}
