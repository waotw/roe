import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = [
    "search",
    "row",
    "count",
    "totalDisplay",
    "tab",
    "statusFilter",
    "sortFilter",
    "tbody",
    "tabContainer",
    "paidToggle",
    "lifetimeToggle",
    "resultsFrame",
    "serverCount",
  ];
  static values = { total: Number, serverMode: Boolean };

  connect() {
    // Load state from URL params or localStorage
    const params = new URLSearchParams(window.location.search);
    let type = this.serverModeValue
      ? params.get("type") || "all"
      : params.get("type") || localStorage.getItem("posts_filter_type") || "all";
    if (
      this.tabTargets.length > 0 &&
      !this.tabTargets.some((t) => t.dataset.type === type)
    ) {
      type = this.tabTargets.some((t) => t.dataset.type === "all")
        ? "all"
        : this.tabTargets[0].dataset.type;
      localStorage.removeItem("posts_filter_type");
    }
    const status = this.serverModeValue
      ? params.get("status") || "all"
      : params.get("status") ||
        localStorage.getItem("posts_filter_status") ||
        "published";
    const sort = this.serverModeValue
      ? params.get("sort") || "date-desc"
      : params.get("sort") ||
        localStorage.getItem("posts_filter_sort") ||
        "date-desc";
    const search = params.get("q") || "";

    // Set initial values
    this.currentType = type;
    this.currentStatus = status;
    this.currentSort = sort;

    // Update UI to match state
    this.setActiveTab(type);
    this.statusFilterTarget.value = status;
    this.sortFilterTarget.value = sort;
    this.searchTarget.value = search;
    if (this.hasPaidToggleTarget && this.serverModeValue) {
      this.paidToggleTarget.checked = params.get("paid") === "1";
    }
    if (this.hasLifetimeToggleTarget && this.serverModeValue) {
      this.lifetimeToggleTarget.checked = params.get("lifetime") === "1";
    }

    // Highlight active status filter
    this.updateFilterIndicators();

    if (this.serverModeValue) {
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
    clearTimeout(this._searchTimer);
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
  }

  updateFilterIndicators() {
    // Status filter
    const statusFilter = this.element.querySelector(
      '[data-posts-filter-target="statusFilter"]',
    );
    if (
      statusFilter &&
      statusFilter.value !== "all" &&
      statusFilter.value !== ""
    ) {
      statusFilter.classList.add("bg-yellow-100", "border-yellow-500");
    }

    // Sort filter
    const sortFilter = this.element.querySelector(
      '[data-posts-filter-target="sortFilter"]',
    );
    if (
      sortFilter &&
      sortFilter.value !== "date-desc" &&
      sortFilter.value !== ""
    ) {
      sortFilter.classList.add("bg-yellow-100", "border-yellow-500");
    }
  }

  filterByType(event) {
    this.currentType = event.currentTarget.dataset.type;
    this.setActiveTab(this.currentType);
    if (this.serverModeValue) return this.navigateServer();
    this.saveState();
    this.updateURL();
    this.applyFilters();
  }

  filterByStatus(event) {
    this.currentStatus = event.target.value;
    if (this.serverModeValue) return this.navigateServer();
    this.saveState();
    this.updateURL();
    this.applyFilters();

    // Update visual indicator
    if (this.currentStatus === "all" || this.currentStatus === "") {
      // ← Use this.currentStatus
      event.target.classList.remove("bg-yellow-100", "border-yellow-500");
    } else {
      event.target.classList.add("bg-yellow-100", "border-yellow-500");
    }
  }

  sortBy(event) {
    this.currentSort = event.target.value;
    if (this.serverModeValue) return this.navigateServer();
    this.saveState();
    this.updateURL();
    this.applyFilters();
  }

  filterByPaid() {
    if (this.serverModeValue) return this.navigateServer();
    this.applyFilters();
  }

  filterBySearch(event) {
    if (this.serverModeValue) {
      clearTimeout(this._searchTimer);
      this._searchTimer = setTimeout(() => this.navigateServer(), 250);
      return;
    }
    this.updateURL();
    this.applyFilters();
  }

  navigateServer() {
    const url = this.buildURL();
    window.history.replaceState({}, "", url);

    if (this.hasResultsFrameTarget) {
      this.resultsFrameTarget.src = url;
    } else if (window.Turbo && typeof window.Turbo.visit === "function") {
      window.Turbo.visit(url, { action: "replace" });
    } else {
      window.location.href = url;
    }
  }

  applyFilters() {
    const query = this.searchTarget.value.toLowerCase().trim();
    let visibleRows = [];

    // Filter rows
    this.rowTargets.forEach((row) => {
      let matches = true;

      // Filter by post type
      if (
        this.currentType !== "all" &&
        row.dataset.postType !== this.currentType
      ) {
        matches = false;
      }

      // Filter by status
      if (
        this.currentStatus !== "all" &&
        row.dataset.status !== this.currentStatus
      ) {
        matches = false;
      }

      // Filter by search query
      if (query && !row.dataset.searchable.includes(query)) {
        matches = false;
      }

      // Audience toggles: paid only, lifetime only, or both.
      const paidChecked =
        this.hasPaidToggleTarget && this.paidToggleTarget.checked;
      const lifetimeChecked =
        this.hasLifetimeToggleTarget && this.lifetimeToggleTarget.checked;
      if (paidChecked && lifetimeChecked) {
        if (row.dataset.paid !== "true" && row.dataset.lifetime !== "true") {
          matches = false;
        }
      } else if (paidChecked && row.dataset.paid !== "true") {
        matches = false;
      } else if (lifetimeChecked && row.dataset.lifetime !== "true") {
        matches = false;
      }

      if (matches) {
        row.style.display = "";
        visibleRows.push(row);
      } else {
        row.style.display = "none";
      }
    });

    // Sort visible rows
    this.sortRows(visibleRows);

    // Update count
    this.countTarget.textContent = visibleRows.length;
  }

  sortRows(rows) {
    const [field, direction] = this.currentSort.split("-");

    rows.sort((a, b) => {
      let aVal, bVal;

      switch (field) {
        case "date":
          aVal = parseInt(a.dataset.date) || 0;
          bVal = parseInt(b.dataset.date) || 0;
          break;
        case "title":
          aVal = a.dataset.title.toLowerCase();
          bVal = b.dataset.title.toLowerCase();
          break;
        case "updated":
          aVal = parseInt(a.dataset.updatedAt) || 0;
          bVal = parseInt(b.dataset.updatedAt) || 0;
          break;
      }

      if (aVal < bVal) return direction === "asc" ? -1 : 1;
      if (aVal > bVal) return direction === "asc" ? 1 : -1;
      return 0;
    });

    // Reorder DOM elements
    rows.forEach((row) => this.tbodyTarget.appendChild(row));
  }

  setActiveTab(type) {
    this.tabTargets.forEach((tab) => {
      if (tab.dataset.type === type) {
        tab.classList.remove("border-transparent", "text-gray-500");
        tab.classList.add("bg-blue-100", "border-blue-600", "text-blue-600");
      } else {
        tab.classList.add("border-transparent", "text-gray-500");
        tab.classList.remove("bg-blue-100", "border-blue-600", "text-blue-600");
      }
    });
  }

  saveState() {
    localStorage.setItem("posts_filter_type", this.currentType);
    localStorage.setItem("posts_filter_status", this.currentStatus);
    localStorage.setItem("posts_filter_sort", this.currentSort);
  }

  buildURL() {
    const params = new URLSearchParams();
    // ?tag= is applied by the server; keep it so a reload stays filtered.
    const tag = new URLSearchParams(window.location.search).get("tag");
    if (tag) params.set("tag", tag);

    if (this.currentType !== "all") params.set("type", this.currentType);
    if (this.currentStatus !== "all") params.set("status", this.currentStatus);
    if (this.currentSort !== "date-desc") params.set("sort", this.currentSort);
    if (this.hasPaidToggleTarget && this.paidToggleTarget.checked) {
      params.set("paid", "1");
    }
    if (this.hasLifetimeToggleTarget && this.lifetimeToggleTarget.checked) {
      params.set("lifetime", "1");
    }

    const query = this.searchTarget.value.trim();
    if (query) params.set("q", query);

    return params.toString()
      ? `${window.location.pathname}?${params.toString()}`
      : window.location.pathname;
  }

  updateURL() {
    window.history.replaceState({}, "", this.buildURL());
  }
}
