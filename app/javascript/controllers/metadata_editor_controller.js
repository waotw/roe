import { Controller } from "@hotwired/stimulus";
import { mediaDuration } from "media_duration";

// Connects to data-controller="metadata-editor"
export default class extends Controller {
  static values = {
    knownFields: Object,
    defaultAuthor: String,
    rawFrontmatter: String,
    originalMetadata: Object,
    postTypes: Object,
    resourceType: String,
    podcastConfigs: Object,
    productCategories: Array,
    productGroups: Array,
    mediaPaths: Object,
    tagOptions: Array,
  };

  static targets = [
    "content",
    "arrow",
    "formView",
    "yamlView",
    "yamlTextarea",
    "toggleBtn",
    "fieldsContainer",
    "addFieldMenu",
    "finalInput",
    "removeButtonTemplate",
    "removeSpacerTemplate",
  ];

  coreFieldNames = [
    "title",
    "subtitle",
    "date",
    "post_type",
    "status",
    "author",
    "tags",
    "related",
    "url_name",
    "image",
    "excerpt",
    "audience",
    "published_to",
    "show_sidebar",
    "image_in_header",
  ];

  connect() {
    // Add initialization flag
    this.isInitializing = true;
    this.isProgrammaticChange = false;

    this.removedFields = new Set();
    this.isYamlView = false;
    this.notifyMetadataChange = this._notifyMetadataChange.bind(this);

    this.restoreSectionState();
    this.setupFormHandler();

    document.addEventListener(
      "click",
      (this.clickOutsideHandler = this.handleClickOutside.bind(this)),
    );

    this.attachChangeListeners();
    this.setupPostTypeListener();
    this.setupPodcastListener();
    this.setupMediaDurationListeners();
    this.setupStatusListener();
    this.setupPublishModalListeners();
    this.setupImageInHeaderListener();
    this.setupGroupListener();

    this.fieldsContainerTarget.addEventListener("click", (e) => {
      if (e.target.closest('[data-action*="removeMetadataField"]')) {
        this.removeMetadataField(e);
      }
    });

    // Rebuild the visible fields when the editor restores a local draft — the
    // draft carries raw YAML, so re-run the same parse the initial load uses.
    this.metadataRestoredHandler = (e) => {
      const yaml = e.detail?.metadata ?? "";
      this.yamlToForm(yaml);
    };
    document.addEventListener(
      "editor:metadata-restored",
      this.metadataRestoredHandler,
    );

    // Initialization complete - now start tracking changes
    // Use setTimeout to ensure all initial DOM updates are complete
    setTimeout(() => {
      this.isInitializing = false;
    }, 100);
  }

  disconnect() {
    document.removeEventListener("click", this.clickOutsideHandler);

    if (this.formHandler) {
      this.formHandler.removeEventListener("submit", this.boundSubmitHandler);
    }

    if (this.boundPublishCancel) {
      document.removeEventListener(
        "publish-modal:cancelled",
        this.boundPublishCancel,
      );
    }
    if (this.boundPublishConfirm) {
      document.removeEventListener(
        "publish-modal:confirmed",
        this.boundPublishConfirm,
      );
    }
    if (this.metadataRestoredHandler) {
      document.removeEventListener(
        "editor:metadata-restored",
        this.metadataRestoredHandler,
      );
    }
  }

  // ========== STATE MANAGEMENT ==========

  restoreSectionState() {
    const savedState = sessionStorage.getItem("metadataEditorOpen");

    if (savedState !== null) {
      const shouldBeOpen = savedState === "true";
      if (shouldBeOpen) {
        this.contentTarget.classList.remove("hidden");
        this.arrowTarget.textContent = "▼";
      } else {
        this.contentTarget.classList.add("hidden");
        this.arrowTarget.textContent = "▶";
      }
    } else {
      // First visit in this tab — sync sessionStorage from the server-rendered
      // visibility so the state survives the next save/redirect. Without this,
      // a new post (rendered open via flash[:new_post]) collapses on first save
      // because sessionStorage was never written.
      const isHidden = this.contentTarget.classList.contains("hidden");
      sessionStorage.setItem("metadataEditorOpen", String(!isHidden));
    }
  }

  setupFormHandler() {
    const form = document.getElementById(`${this.resourceTypeValue}-form`);
    if (form) {
      this.formHandler = form;
      this.boundSubmitHandler = this.handleSubmit.bind(this);
      form.addEventListener("submit", this.boundSubmitHandler);
    }

    // Prevent Enter inside metadata text inputs / selects from submitting
    // the form. Users expect Save to happen only via Cmd/Ctrl+S or the
    // Save button, not from hitting Enter while editing a metadata field.
    // Textareas are unaffected (newline is meaningful there).
    this.boundMetadataKeydown = this.handleMetadataKeydown.bind(this);
    this.element.addEventListener("keydown", this.boundMetadataKeydown);
  }

  handleMetadataKeydown(event) {
    if (event.key !== "Enter") return;

    const target = event.target;
    if (!target) return;

    const tag = target.tagName;
    if (tag === "TEXTAREA") return;
    if (tag === "BUTTON") return;

    // Only intercept inputs inside the metadata editor (not the content
    // textarea or any other inputs elsewhere on the page).
    if (!this.element.contains(target)) return;

    event.preventDefault();
  }

  handleSubmit(e) {
    const finalYaml = this.isYamlView
      ? this.yamlTextareaTarget.value
      : this.formToYaml();

    this.finalInputTarget.value = finalYaml;
  }

  // ========== TOGGLE ACTIONS ==========

  toggleMetadataSection() {
    this.contentTarget.classList.toggle("hidden");
    const isHidden = this.contentTarget.classList.contains("hidden");
    this.arrowTarget.textContent = isHidden ? "▶" : "▼";

    // Save state to sessionStorage
    sessionStorage.setItem("metadataEditorOpen", !isHidden);
  }

  toggleMetadataView() {
    this.isYamlView = !this.isYamlView;

    if (this.isYamlView) {
      // Show the current form state as YAML (not the stale file frontmatter)
      this.yamlTextareaTarget.value = this.formToYaml();

      this.formViewTarget.classList.add("hidden");
      this.yamlViewTarget.classList.remove("hidden");
      this.toggleBtnTarget.textContent = "Edit as Form";

      if (this.contentTarget.classList.contains("hidden")) {
        this.contentTarget.classList.remove("hidden");
        this.arrowTarget.textContent = "▼";
      }
    } else {
      try {
        this.yamlToForm(this.yamlTextareaTarget.value);
        this.formViewTarget.classList.remove("hidden");
        this.yamlViewTarget.classList.add("hidden");
        this.toggleBtnTarget.textContent = "RAW";

        if (this.contentTarget.classList.contains("hidden")) {
          this.contentTarget.classList.remove("hidden");
          this.arrowTarget.textContent = "▼";
        }
      } catch (e) {
        console.error("YAML parsing error:", e);
        alert("Invalid YAML syntax: " + e.message);
        return;
      }
    }

    this.attachChangeListeners();
    this.setupPostTypeListener();
    this.setupStatusListener();
    this._notifyMetadataChange();
  }

  toggleAddFieldMenu() {
    this.addFieldMenuTarget.classList.toggle("hidden");
  }

  handleClickOutside(e) {
    if (
      this.hasAddFieldMenuTarget &&
      !this.addFieldMenuTarget.classList.contains("hidden") &&
      !e.target.closest('[data-action*="toggleAddFieldMenu"]') &&
      !e.target.closest('[data-metadata-editor-target="addFieldMenu"]')
    ) {
      this.addFieldMenuTarget.classList.add("hidden");
    }
  }

  // ========== FIELD ACTIONS ==========

  addKnownField(event) {
    const fieldName = event.currentTarget.dataset.fieldName;
    this._addKnownFieldByName(fieldName, null, true);
  }

  // Programmatic version — called internally without a click event
  // toggleMenu=false skips closing the add-field dropdown (it isn't open)
  _addKnownFieldByName(fieldName, initialValue = null, toggleMenu = false) {
    // Already a row for it: use that row rather than add a second. Two rows
    // with one name write whichever comes last. A row hidden by the post
    // type is shown again.
    const existing = this.fieldsContainerTarget.querySelector(
      `.metadata-field-row[data-field-name="${fieldName}"]`,
    );
    if (existing) {
      existing.style.display = "";
      existing.classList.remove("hidden");
      this.removedFields.delete(fieldName);
      this.addFieldMenuTarget
        .querySelector(`[data-available-field="${fieldName}"]`)
        ?.remove();
      if (toggleMenu) this.toggleAddFieldMenu();
      existing.querySelector("[data-metadata-field]")?.focus();
      this._notifyMetadataChange();
      return;
    }

    const config = this.knownFieldsValue[fieldName];
    // A checkbox centres against its label, and the label drops the top
    // padding that exists to line up with text — matching the ERB. Hardcoding
    // items-start and pt-1.5 is why a checkbox added from the menu sat off
    // until a save re-rendered it server-side.
    const isCheckbox = config.type === "checkbox";
    const container = this.fieldsContainerTarget;

    // Adding a field back undoes an earlier removal. Without this, formToYaml
    // deletes it again at the end (removedFields wins), so a field removed and
    // then re-added in the same session silently never saved.
    this.removedFields.delete(fieldName);

    const row = document.createElement("div");
    row.className = `metadata-field-row flex ${isCheckbox ? "items-center" : "items-start"} gap-2`;
    row.dataset.fieldName = fieldName;

    // What a field starts as when added from the menu.
    //
    // A field carrying its own `default` wins — show_sidebar sets one per
    // resource type, because adding it only ever means "do the opposite of
    // what the scope already does".
    //
    // Otherwise a checkbox starts ticked: adding `image_in_header` and leaving
    // it unticked writes what not adding it would have written, so the click
    // would accomplish nothing. Reaching for a field is a statement of intent.
    const defaultValue =
      initialValue !== null
        ? initialValue
        : fieldName === "author" && config.default_from_config
          ? this.defaultAuthorValue
          : config.default !== undefined && config.default !== null
            ? config.default
            : config.type === "checkbox"
              ? "true"
              : "";

    const inputHtml = this.buildInputHtml(fieldName, config, defaultValue);

    // Conditionally add delete button (not for required fields)
    const deleteButton = this.removeButtonHtml(config.required);

    // Field and note share one column, mirroring the ERB partial — the note
    // then lines up with the field without anything having to reproduce the
    // label's width. A row built here used to be flat, so a field added from
    // the menu rendered without its note while the same field rendered on page
    // load had one.
    const noteHtml = config.note
      ? `<p class="text-xs text-gray-500 mt-1 mb-0.5">${config.note}</p>`
      : "";

    row.innerHTML = `
      <label class="font-mono text-xs px-2 py-1 text-gray-700 metadata-label shrink-0 ${isCheckbox ? '' : 'pt-1.5'}">
        ${config.label}:
      </label>
      <div class="flex-1 min-w-0 max-w-[500px]">
        <div class="flex ${isCheckbox ? "items-center" : "items-start"} gap-2">
          ${inputHtml}
        </div>
        ${noteHtml}
      </div>
      ${deleteButton}
    `;

    // Insert in correct position
    const insertBefore = this.findInsertionPoint(fieldName);
    if (insertBefore) {
      container.insertBefore(row, insertBefore);
    } else {
      container.appendChild(row);
    }

    // Hide this field from the menu
    this.addFieldMenuTarget
      .querySelector(`[data-available-field="${fieldName}"]`)
      ?.remove();

    // Check if menu is now empty (except custom field option)
    const remainingFields = this.addFieldMenuTarget.querySelectorAll(
      "[data-available-field]",
    );
    if (remainingFields.length === 0) {
      this.addFieldMenuTarget.querySelector(".border-t")?.remove();
    }

    if (toggleMenu) this.toggleAddFieldMenu();
    this.attachChangeListeners();

    if (fieldName === "post_type") {
      this.setupPostTypeListener();
    }

    if (fieldName === "status") {
      this.setupStatusListener();
    }

    // Add listeners for audio/video fields
    if (fieldName === "audio" || fieldName === "video") {
      this.setupMediaDurationListeners();
    }

    if (fieldName === "group") {
      this.setupGroupListener();
    }

    // The listener from connect() bound to the image input that existed at
    // load; an image field added from the menu needs its own, or picking
    // an image never surfaces image_in_header until a save re-renders.
    if (fieldName === "image") {
      this.setupImageInHeaderListener();
    }

    // digital_product_controller adds file_guid when the digital box is
    // ticked, but it listens for input/change — and a field added from the
    // menu arrives ticked without either firing, so the GUID row didn't
    // show until the next click anywhere in the editor. Fire the event it's
    // waiting for so both rows land together, with the link and warning.
    if (fieldName === "digital") {
      row
        .querySelector('[data-metadata-field="digital"]')
        ?.dispatchEvent(new Event("change", { bubbles: true }));
    }

    this._notifyMetadataChange();

    // Focus the input only when triggered by user action
    if (toggleMenu) {
      const input = row.querySelector("[data-metadata-field]");
      if (input) input.focus();
    }
  }

  addCustomField() {
    const container = this.fieldsContainerTarget;

    const row = document.createElement("div");
    row.className = "metadata-field-row flex items-start gap-2";

    row.innerHTML = `
      <input type="text"
             value=""
             placeholder="field_name"
             class="font-mono text-xs px-2 py-1 border border-gray-300 metadata-label"
             data-custom-key>
      <input type="text"
             value=""
             placeholder="value"
             class="flex-1 font-mono text-xs px-2 py-1 border border-gray-300"
             data-custom-value
             data-multiline>
      ${this.removeButtonHtml()}
    `;

    container.appendChild(row);
    this.toggleAddFieldMenu();
    this.attachChangeListeners();
    this._notifyMetadataChange();

    // Focus the key input
    const keyInput = row.querySelector("[data-custom-key]");
    if (keyInput) {
      keyInput.focus();
    }
  }

  removeMetadataField(event) {
    // When called via event delegation, find the actual button
    const button =
      event.currentTarget.closest('[data-action*="removeMetadataField"]') ||
      event.currentTarget;
    const row = button.closest(".metadata-field-row");

    if (!row) return;

    const fieldName = row.dataset.fieldName;

    // Double-check we're not removing a required field
    if (fieldName && this.knownFieldsValue[fieldName]?.required) {
      return;
    }

    // Track that this field was explicitly removed
    if (fieldName) {
      this.removedFields.add(fieldName);

      // Add field back to the Add Field menu if it's a known field
      if (this.knownFieldsValue[fieldName]) {
        this.restoreFieldToMenu(fieldName);
      }
    }

    row.remove();

    // image_in_header only means something with an image. Removing the
    // image takes it with it (unless it was saved that way, which
    // updateImageInHeaderVisibility already respects).
    if (fieldName === "image") {
      this.updateImageInHeaderVisibility("");
    }

    this._notifyMetadataChange();
  }

  restoreFieldToMenu(fieldName) {
    // Don't add if already in menu
    if (
      this.addFieldMenuTarget.querySelector(
        `[data-available-field="${fieldName}"]`,
      )
    ) {
      return;
    }

    // Create the menu button
    const button = document.createElement("button");
    button.type = "button";
    button.dataset.action = "click->metadata-editor#addKnownField";
    button.dataset.fieldName = fieldName;
    button.className =
      "block w-full text-left px-3 py-1.5 hover:bg-gray-100 text-xs font-mono";
    button.dataset.availableField = fieldName;
    button.textContent = fieldName;

    // Find correct insertion point based on known fields order
    const fieldOrder = Object.keys(this.knownFieldsValue);
    const targetIndex = fieldOrder.indexOf(fieldName);

    // Find the first existing menu item that should come after this one
    let insertBefore = null;
    for (let i = targetIndex + 1; i < fieldOrder.length; i++) {
      const laterField = fieldOrder[i];
      const laterButton = this.addFieldMenuTarget.querySelector(
        `[data-available-field="${laterField}"]`,
      );
      if (laterButton) {
        insertBefore = laterButton;
        break;
      }
    }

    if (insertBefore) {
      this.addFieldMenuTarget.insertBefore(button, insertBefore);
    } else {
      // Insert before the divider (last element before Custom field)
      const divider = this.addFieldMenuTarget.querySelector(".border-t");
      if (divider) {
        this.addFieldMenuTarget.insertBefore(button, divider);
      } else {
        this.addFieldMenuTarget.appendChild(button);
      }
    }

    // Re-show the divider if it was hidden
    const divider = this.addFieldMenuTarget.querySelector(".border-t");
    if (divider) {
      divider.style.display = "";
    }
  }

  // ========== HELPER METHODS ==========

  // The × that removes a field, or (required) an invisible copy holding its
  // place. Written once, in shared/_metadata_remove_button, and cloned from
  // the <template>s _metadata_editor renders — so rows built here look like
  // rows drawn on page load.
  removeButtonHtml(required = false) {
    const template = required
      ? this.hasRemoveSpacerTemplateTarget && this.removeSpacerTemplateTarget
      : this.hasRemoveButtonTemplateTarget && this.removeButtonTemplateTarget;
    return template ? template.innerHTML.trim() : "";
  }

  isFieldRequired(fieldName) {
    // Check base config first
    if (this.knownFieldsValue[fieldName]?.required) {
      return true;
    }

    // Check post-type-specific requirements
    const postTypeField = this.element.querySelector(
      '[data-metadata-field="post_type"]',
    );
    if (!postTypeField) return false;

    const currentType = postTypeField.value;
    if (!currentType || !this.postTypesValue[currentType]) return false;

    const typeConfig = this.postTypesValue[currentType];
    const fieldConfig = typeConfig.metadata_fields?.find(
      (f) => f.name === fieldName,
    );

    return fieldConfig?.required === true;
  }

  escapeHtml(value) {
    return String(value ?? "")
      .replace(/&/g, "&amp;")
      .replace(/"/g, "&quot;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;");
  }

  // A field that can hold lines (multiline_field_controller): a textarea
  // when the value has a line break, a text input when it doesn't.
  multilineFieldHtml(value, attributes) {
    const text = String(value ?? "");
    if (text.includes("\n")) {
      const rows = Math.max(2, text.split("\n").length);
      return `<textarea ${attributes} rows="${rows}" data-multiline>${this.escapeHtml(text)}</textarea>`;
    }
    return `<input type="text" value="${this.escapeHtml(text)}" ${attributes} data-multiline>`;
  }

  // Same markup as shared/_tag_field.html.erb; tag_field_controller.js
  // draws the boxes from the hidden input's value.
  tagFieldHtml(escapedValue) {
    const options = JSON.stringify(
      this.hasTagOptionsValue ? this.tagOptionsValue : [],
    ).replace(/"/g, "&quot;");
    return `<div class="flex-1 relative" data-controller="tag-field" data-tag-field-options-value="${options}">
              <input type="hidden" id="metadata-field-tags" name="metadata_fields[tags]"
                     value="${escapedValue}" data-metadata-field="tags" data-tag-field-target="value">
              <div class="flex flex-wrap items-center gap-1 w-full min-h-[1.625rem] px-1 py-0.5 border border-gray-300 bg-white cursor-text"
                   data-action="click->tag-field#focus">
                <span class="contents" data-tag-field-target="chips"></span>
                <input type="text" data-tag-field-target="entry" placeholder="Add a tag…" autocomplete="off"
                       class="flex-1 min-w-[6rem] border-0 px-1 py-0.5 font-mono text-xs bg-transparent focus:ring-0 focus:outline-none"
                       data-action="input->tag-field#typed focus->tag-field#suggest keydown->tag-field#keydown blur->tag-field#commit">
              </div>
              <div data-tag-field-target="dropdown"
                   class="hidden absolute top-full left-0 right-0 mt-1 bg-white border border-gray-800 shadow-lg z-50 max-h-48 overflow-y-auto"></div>
            </div>`;
  }

  buildInputHtml(fieldName, config, value) {
    const escapedValue = String(value)
      .replace(/&/g, "&amp;")
      .replace(/"/g, "&quot;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;");

    switch (config.type) {
      case "text":
        const readonlyClass = config.readonly
          ? " bg-gray-100 text-gray-600"
          : "";
        const readonlyAttr = config.readonly ? " readonly" : "";

        if (fieldName === "tags") return this.tagFieldHtml(escapedValue);

        // Special handling for category/group fields with autocomplete. Both
        // reuse the shared autocomplete controller; only the option list differs
        // (categories vs the group registry from store.yml).
        if (
          this.resourceTypeValue === "product" &&
          (fieldName === "category" || fieldName === "group")
        ) {
          const options =
            fieldName === "group"
              ? this.hasProductGroupsValue
                ? this.productGroupsValue
                : []
              : this.hasProductCategoriesValue
                ? this.productCategoriesValue
                : [];
          const escapedCategories = JSON.stringify(options).replace(
            /"/g,
            "&quot;",
          );

          return `<div class="flex-1 relative"
                       data-controller="autocomplete"
                       data-autocomplete-options-value="${escapedCategories}">
                    <input type="text"
                           id="metadata-field-${fieldName}"
                           name="metadata_fields[${fieldName}]"
                           value="${escapedValue}"
                           autocomplete="off"
                           class="w-full font-mono text-xs px-2 py-1 border border-gray-300"
                           data-metadata-field="${fieldName}"
                           data-autocomplete-target="input"
                           data-action="input->autocomplete#filter focus->autocomplete#showDropdown keydown->autocomplete#navigate"
                           ${config.hint ? `placeholder="${config.hint}"` : ""}>
                    <div data-autocomplete-target="dropdown"
                         class="hidden absolute top-full left-0 right-0 mt-1 bg-white border border-gray-800 shadow-lg z-50 max-h-48 overflow-y-auto">
                    </div>
                  </div>`;
        }

        // Media fields (audio/video/image/captions): mirror the ERB
        // partial's media-field + autocomplete wrapper so dynamically-added
        // media fields behave identically to ones rendered on initial load.
        const mediaFieldKinds = {
          audio: "audio",
          video: "video",
          image: "image",
          captions: "file",
        };
        if (mediaFieldKinds[fieldName]) {
          const kind = mediaFieldKinds[fieldName];
          const paths =
            (this.hasMediaPathsValue && this.mediaPathsValue[kind]) || [];
          const acEnabled = paths.length > 0;
          const escapedPaths = JSON.stringify(paths).replace(/"/g, "&quot;");
          const acControllers = acEnabled
            ? "media-field autocomplete"
            : "media-field";
          const acOptionsAttr = acEnabled
            ? `data-autocomplete-options-value="${escapedPaths}"`
            : "";
          const acTargetAttr = acEnabled
            ? 'data-autocomplete-target="input"'
            : "";
          const acActionFragment = acEnabled
            ? "input->autocomplete#filter keydown->autocomplete#navigate"
            : "";
          const dropdown = acEnabled
            ? `<div data-autocomplete-target="dropdown" class="hidden absolute top-full left-0 right-0 mt-1 bg-white border border-gray-800 shadow-lg z-50 max-h-48 overflow-y-auto"></div>`
            : "";

          return `<div class="flex-1 flex flex-col gap-1 ${acEnabled ? "relative" : ""}"
                       data-controller="${acControllers}"
                       data-media-field-kind-value="${kind}"
                       ${acOptionsAttr}>
                    <div class="flex gap-1">
                    <input type="text"
                           id="metadata-field-${fieldName}"
                           name="metadata_fields[${fieldName}]"
                           value="${escapedValue}"
                           autocomplete="off"
                           class="w-full min-w-0 font-mono text-xs px-2 py-1 border border-gray-300"
                           data-metadata-field="${fieldName}"
                           data-media-field-target="input"
                           ${acTargetAttr}
                           data-action="input->media-field#checkDebounced ${acActionFragment} blur->media-field#check change->media-field#check"
                           ${config.hint ? `placeholder="${config.hint}"` : ""}>
                    ${
                      kind === "file"
                        ? ""
                        : `<button type="button" data-action="click->media-field#choose" data-test="metadata-choose-media"
                                   class="shrink-0 uppercase text-xs px-2 border border-blue-800 bg-blue-200 hover:bg-blue-300 font-mono rounded-xs">Choose…</button>`
                    }
                    </div>
                    ${dropdown}
                    <p class="text-xs text-red-600 hidden" data-media-field-target="warning">
                      ⚠ File not found under <code>site/media/</code>.
                    </p>
                  </div>`;
        }

        if (config.multiline) {
          return this.multilineFieldHtml(
            value,
            `id="metadata-field-${fieldName}" name="metadata_fields[${fieldName}]" autocomplete="off" class="flex-1 font-mono text-xs px-2 py-1 border border-gray-300" data-metadata-field="${fieldName}" ${config.hint ? `placeholder="${config.hint}"` : ""}`,
          );
        }

        return `<input type="text"
                         id="metadata-field-${fieldName}"
                         name="metadata_fields[${fieldName}]"
                         value="${escapedValue}"
                         autocomplete="off"
                         class="flex-1 font-mono text-xs px-2 py-1 border border-gray-300${readonlyClass}"
                         data-metadata-field="${fieldName}"
                         ${config.hint ? `placeholder="${config.hint}"` : ""}${readonlyAttr}>`;

      case "datetime":
        let datetimeValue = value;
        if (value && value.includes("T")) {
          datetimeValue = value.slice(0, 16);
        }
        return `<input type="datetime-local"
                       id="metadata-field-${fieldName}"
                       name="metadata_fields[${fieldName}]"
                       value="${datetimeValue}"
                       class="flex-1 font-mono text-xs px-2 py-1 border border-gray-300"
                       data-metadata-field="${fieldName}">`;

      case "select":
        const options = config.options
          .map(
            (opt) =>
              `<option value="${opt}" ${opt === value ? "selected" : ""}>${opt}</option>`,
          )
          .join("");
        return `<select id="metadata-field-${fieldName}"
                        name="metadata_fields[${fieldName}]"
                        class="flex-1 font-mono text-xs px-2 py-1 border border-gray-300"
                        data-metadata-field="${fieldName}">
                  <option value="">-- select --</option>
                  ${options}
                </select>`;

      case "textarea":
        return `<textarea id="metadata-field-${fieldName}"
                          name="metadata_fields[${fieldName}]"
                          rows="2"
                          class="flex-1 font-mono text-xs px-2 py-1 border border-gray-300"
                          data-metadata-field="${fieldName}">${value}</textarea>`;

      // Mirrors the ERB partial's checkbox branch. Its absence is why adding
      // explicit / image_in_header / primary / show_sidebar from the menu
      // produced a label and a delete button with nothing between them: they
      // used to be selects, and `digital` — the only checkbox before — is
      // always rendered by the server, so it never came through here.
      case "checkbox":
        return `<label class="flex-1 flex items-center gap-2 cursor-pointer">
                  <input type="checkbox"
                         id="metadata-field-${fieldName}"
                         data-metadata-field="${fieldName}"
                         ${String(value) === "true" ? "checked" : ""}>
                  ${config.hint ? `<span class="text-xs text-gray-500">${config.hint}</span>` : ""}
                </label>`;

      default:
        return "";
    }
  }

  findInsertionPoint(fieldName) {
    const container = this.fieldsContainerTarget;
    const fieldOrder = Object.keys(this.knownFieldsValue);
    const targetIndex = fieldOrder.indexOf(fieldName);

    if (targetIndex === -1) return null;

    // First, try to find a field that should come AFTER this one (existing behavior)
    for (let i = targetIndex + 1; i < fieldOrder.length; i++) {
      const laterFieldName = fieldOrder[i];
      const laterRow = container.querySelector(
        `.metadata-field-row[data-field-name="${laterFieldName}"]`,
      );

      if (laterRow && laterRow.style.display !== "none") {
        return laterRow;
      }
    }

    // If no field found after, try to find a field that should come BEFORE this one
    // and insert after it (by finding the next field after that one)
    for (let i = targetIndex - 1; i >= 0; i--) {
      const earlierFieldName = fieldOrder[i];
      const earlierRow = container.querySelector(
        `.metadata-field-row[data-field-name="${earlierFieldName}"]`,
      );

      if (earlierRow && earlierRow.style.display !== "none") {
        // Found a field before this one, insert after it
        return earlierRow.nextElementSibling;
      }
    }

    return null;
  }

  // ========== YAML CONVERSION ==========

  // A value holding other values: an object, or a list with objects or
  // lists in it. Not a plain list of words.
  isNestedValue(value) {
    if (value === null || typeof value !== "object") return false;
    if (!Array.isArray(value)) return true;
    return value.some((item) => item !== null && typeof item === "object");
  }

  // A list or group written as JSON on one line ("[...]" / "{...}"), or null
  // when the text isn't one. JSON is YAML, so it saves as the same data.
  parseJsonValue(text) {
    const trimmed = String(text ?? "").trim();
    if (!/^\[[\s\S]*\]$|^\{[\s\S]*\}$/.test(trimmed)) return null;
    try {
      const parsed = JSON.parse(trimmed);
      return parsed !== null && typeof parsed === "object" ? parsed : null;
    } catch {
      return null;
    }
  }

  formatYamlValue(value, fieldName = null) {
    // Kept as YAML lines the form can't show (the YAML view's indented block).
    if (
      value &&
      typeof value === "object" &&
      typeof value.__yaml === "string"
    ) {
      return value.__yaml === "" ? '""' : `\n${value.__yaml}`;
    }
    if (
      value !== null &&
      typeof value === "object" &&
      fieldName !== "tags" &&
      fieldName !== "related" &&
      fieldName !== "redirect_from" &&
      (this.isNestedValue(value) || !this.knownFieldsValue[fieldName])
    ) {
      return JSON.stringify(value);
    }

    // List fields (tags, related, redirect_from) — convert comma-separated to a YAML array.
    if (
      fieldName === "tags" ||
      fieldName === "related" ||
      fieldName === "redirect_from"
    ) {
      if (value === null || value === undefined || value === "") {
        return "[]";
      }

      const strValue = String(value).trim();
      if (strValue === "" || strValue === "[]") {
        return "[]";
      }

      // Parse comma-separated tags
      const tags = strValue
        .split(",")
        .map((tag) => tag.trim())
        .filter((tag) => tag !== "");

      if (tags.length === 0) {
        return "[]";
      }

      // Format as YAML array with quotes
      return "[" + tags.map((tag) => `"${tag}"`).join(", ") + "]";
    }

    // Standard formatting for other fields
    if (value === null || value === undefined) {
      return '""';
    }

    const strValue = String(value);

    if (strValue === "") {
      return '""';
    }

    // Keep leading-zero strings ("01", "001", "010") quoted so YAML preserves
    // the exact formatting instead of stripping zeros or parsing octal.
    if (!isNaN(strValue) && strValue.trim() !== "" && !/^0\d/.test(strValue.trim())) {
      return strValue;
    }

    if (strValue === "true" || strValue === "false") {
      return strValue;
    }

    // A custom field's list, shown as JSON (["a", "b"]), saves as a list.
    if (!this.knownFieldsValue[fieldName] && this.parseJsonValue(strValue)) {
      return JSON.stringify(this.parseJsonValue(strValue));
    }

    if (/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(strValue)) {
      const minutePrecision = strValue.slice(0, 16);
      return `"${minutePrecision}Z"`;
    }

    // A value with lines is a `|-` block, as HasMetadata writes it — inside
    // double quotes YAML would fold each line break into a space. `|2-` when
    // the first line starts with a space, which YAML would otherwise read as
    // the indentation.
    if (strValue.includes("\n")) {
      const lines = strValue.replace(/\r\n?/g, "\n").split("\n");
      const indicator = /^\s/.test(lines[0]) ? "|2-" : "|-";
      return (
        indicator +
        lines.map((line) => (line === "" ? "" : `\n  ${line}`) || "\n").join("")
      );
    }

    return `"${strValue.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
  }

  formToYaml() {
    const fields = { ...this.originalMetadataValue };

    // Update with form values - ONLY VISIBLE FIELDS
    this.element.querySelectorAll("[data-metadata-field]").forEach((input) => {
      const row = input.closest(".metadata-field-row");

      if (row && row.style.display === "none") {
        return;
      }

      const fieldName = input.dataset.metadataField;
      // An unchecked box still has a .value ("on"), so reading that would
      // write true for every one of them.
      let value =
        input.type === "checkbox"
          ? input.checked
            ? "true"
            : "false"
          : input.value.trim();
      fields[fieldName] = value;
    });

    // Remove fields that were explicitly deleted by user
    this.removedFields.forEach((field) => {
      delete fields[field];
    });

    // Update with custom fields (only visible)
    this.element.querySelectorAll("[data-custom-key]").forEach((keyInput) => {
      const row = keyInput.closest(".metadata-field-row");

      if (row && row.style.display === "none") {
        return;
      }

      const valueInput = keyInput.nextElementSibling;
      const key = keyInput.value.trim();
      const value = valueInput.value.trim();

      if (key !== "") {
        fields[key] = value;
      }
    });

    // Nested values, kept as they came (shown, not edited, in the form).
    this.element.querySelectorAll("[data-nested-field]").forEach((input) => {
      const row = input.closest(".metadata-field-row");
      if (row && row.style.display === "none") return;
      try {
        fields[input.dataset.nestedField] = JSON.parse(input.value);
      } catch {
        // Leave the original value in place.
      }
    });

    // Separate known fields from custom fields
    const knownFields = {};
    const customFields = {};

    for (const [key, value] of Object.entries(fields)) {
      if (this.knownFieldsValue[key]) {
        knownFields[key] = value;
      } else {
        customFields[key] = value;
      }
    }

    let yaml = "";

    // Output known fields in config order
    Object.keys(this.knownFieldsValue).forEach((key) => {
      if (knownFields.hasOwnProperty(key)) {
        yaml += `${key}: ${this.formatYamlValue(knownFields[key], key)}\n`;
      }
    });

    // Then output custom fields (sorted alphabetically)
    Object.keys(customFields)
      .sort()
      .forEach((key) => {
        yaml += `${key}: ${this.formatYamlValue(customFields[key], key)}\n`;
      });

    return yaml;
  }

  yamlToForm(yamlText) {
    const lines = yamlText.split("\n");
    const fields = {};

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (!line.trim()) continue;
      // A line that's indented belongs to the key above it.
      if (/^\s/.test(line)) continue;

      const colonIndex = line.indexOf(":");
      if (colonIndex === -1) continue;

      let key = line.substring(0, colonIndex).trim();
      let value = line.substring(colonIndex + 1).trim();

      // A nested value written as YAML lines (indented below an empty
      // `key:`): kept as those lines, since the form can't show them.
      // Known list fields (tags, related, redirect_from) written as a
      // block list (`- item`) parse back into their comma-separated input.
      if (
        value === "" &&
        i + 1 < lines.length &&
        /^(\s+|- )/.test(lines[i + 1])
      ) {
        const body = [];
        while (
          i + 1 < lines.length &&
          (/^(\s+|- )/.test(lines[i + 1]) || lines[i + 1] === "")
        ) {
          body.push(lines[++i]);
        }
        while (body.length && body[body.length - 1].trim() === "") body.pop();
        if (key === "tags" || key === "related" || key === "redirect_from") {
          const nonBlank = body.filter((l) => l.trim() !== "");
          if (nonBlank.every((l) => /^\s*-\s+/.test(l))) {
            fields[key] = nonBlank
              .map((l) =>
                l
                  .replace(/^\s*-\s+/, "")
                  .trim()
                  .replace(/^["']|["']$/g, ""),
              )
              .filter((item) => item !== "")
              .join(", ");
            continue;
          }
        }
        fields[key] = { __yaml: body.join("\n") };
        continue;
      }

      // A list or group on one line as JSON (how the form writes them).
      const json = this.parseJsonValue(value);
      if (json && this.isNestedValue(json)) {
        fields[key] = json;
        continue;
      }

      // A block of lines (`key: |` or `key: >`): its indented lines below.
      const block = value.match(/^([|>])([1-9])?([+-])?([1-9])?\s*$/);
      if (block) {
        const body = [];
        while (
          i + 1 < lines.length &&
          (/^\s/.test(lines[i + 1]) || lines[i + 1] === "")
        ) {
          body.push(lines[++i]);
        }
        while (body.length && body[body.length - 1].trim() === "") body.pop();
        const width =
          Number(block[2] || block[4]) ||
          Math.min(
            ...body
              .filter((l) => l.trim())
              .map((l) => l.match(/^\s*/)[0].length),
          );
        const text = body.map((l) => l.slice(width));
        fields[key] =
          block[1] === "|"
            ? text.join("\n")
            : text.join("\n").replace(/([^\n])\n(?=[^\n])/g, "$1 ");
        continue;
      }

      // List fields (tags, related, redirect_from) — parse the YAML array back to comma-separated.
      if (key === "tags" || key === "related" || key === "redirect_from") {
        if (value === "[]" || value === "") {
          fields[key] = "";
          continue;
        }

        // Parse array format: ["tag1", "tag2"]
        if (value.startsWith("[") && value.endsWith("]")) {
          const arrayContent = value.slice(1, -1);
          const tags = arrayContent
            .split(",")
            .map((tag) => tag.trim().replace(/^["']|["']$/g, ""))
            .filter((tag) => tag !== "");
          fields[key] = tags.join(", ");
          continue;
        }
      }

      // Standard parsing for other fields
      if (value.startsWith('"') && value.endsWith('"') && value.length > 1) {
        // Double quotes: \" \\ and \n are escapes.
        value = value
          .slice(1, -1)
          .replace(/\\(["\\n])/g, (_, c) => (c === "n" ? "\n" : c));
      } else if (
        value.startsWith("'") &&
        value.endsWith("'") &&
        value.length > 1
      ) {
        value = value.slice(1, -1).replace(/''/g, "'");
      }

      fields[key] = value;
    }

    // Clear and rebuild form
    const container = this.fieldsContainerTarget;
    container.innerHTML = "";

    // First add known fields in the correct order (based on knownFieldsValue order)
    Object.keys(this.knownFieldsValue).forEach((key) => {
      if (fields.hasOwnProperty(key)) {
        this.addKnownFieldToForm(key, fields[key]);
      }
    });

    // Then add custom fields at the end
    Object.keys(fields).forEach((key) => {
      if (!this.knownFieldsValue[key]) {
        this.addCustomFieldToForm(key, fields[key]);
      }
    });

    this.syncWithRebuiltRows();
  }

  // After the rows are rebuilt from YAML (Restore, back from RAW, or a post
  // type adding its fields), make + Add Field match them, as adding and
  // removing a field by hand already does. A rebuild left the menu as it
  // was, so a restored url_name was still offered and adding it made a
  // second row.
  syncWithRebuiltRows() {
    // A row hidden because the post type doesn't use it isn't saved
    // (formToYaml skips it), so it counts as absent and stays in the menu.
    const present = new Set(
      Array.from(
        this.fieldsContainerTarget.querySelectorAll(".metadata-field-row"),
      )
        .filter((row) => row.style.display !== "none")
        .map((row) => row.dataset.fieldName),
    );
    Object.entries(this.knownFieldsValue).forEach(([name, config]) => {
      if (present.has(name)) {
        this.addFieldMenuTarget
          .querySelector(`[data-available-field="${name}"]`)
          ?.remove();
      } else if (config.available !== false) {
        // Same rule as the server's menu: a known field not in the file, and
        // not one kept out of the menu (show_sidebar without a sidebar).
        this.restoreFieldToMenu(name);
      }
    });
  }

  addKnownFieldToForm(fieldName, value) {
    const config = this.knownFieldsValue[fieldName];
    // A checkbox centres against its label, and the label drops the top
    // padding that exists to line up with text — matching the ERB. Hardcoding
    // items-start and pt-1.5 is why a checkbox added from the menu sat off
    // until a save re-rendered it server-side.
    const isCheckbox = config.type === "checkbox";
    const container = this.fieldsContainerTarget;

    const row = document.createElement("div");
    row.className = `metadata-field-row flex ${isCheckbox ? "items-center" : "items-start"} gap-2`;
    row.dataset.fieldName = fieldName;

    // Build input HTML
    const inputHtml = this.buildInputHtml(fieldName, config, value);

    // Check if required (base config OR post-type-specific)
    const isRequired = this.isFieldRequired(fieldName);
    const asterisk = isRequired
      ? '<span class="text-red-600 ml-0.5">*</span>'
      : "";

    // Define delete button (must be BEFORE row.innerHTML)
    const deleteButton = this.removeButtonHtml(isRequired);

    // Now use all the variables
    row.innerHTML = `
      <label class="font-mono text-xs px-2 py-1 text-gray-700 metadata-label shrink-0 ${isCheckbox ? '' : 'pt-1.5'}">
        ${config.label}${asterisk}:
      </label>
      <div class="flex-1 min-w-0 max-w-[500px]">
        <div class="flex ${isCheckbox ? "items-center" : "items-start"} gap-2">
          ${inputHtml}
        </div>
        ${config.note ? `<p class="text-xs text-gray-500 mt-1 mb-0.5">${config.note}</p>` : ""}
      </div>
      ${deleteButton}
    `;

    // Insert in correct position based on known_fields_config order
    const insertBefore = this.findInsertionPoint(fieldName);
    if (insertBefore) {
      container.insertBefore(row, insertBefore);
    } else {
      container.appendChild(row);
    }

    // Focus the input
    const input = row.querySelector("[data-metadata-field]");
    if (input) {
      input.focus();
    }
  }

  addCustomFieldToForm(key, value) {
    const container = this.fieldsContainerTarget;

    const row = document.createElement("div");
    row.className = "metadata-field-row flex items-start gap-2";

    // A nested value: shown and kept, as _metadata_editor draws it.
    if (value !== null && typeof value === "object") {
      row.dataset.fieldName = key;
      row.dataset.test = "nested-field";
      const count = Array.isArray(value)
        ? value.length
        : Object.keys(value).length;
      const summary =
        value.__yaml !== undefined
          ? "Nested values"
          : Array.isArray(value)
            ? `${count} ${count === 1 ? "item" : "items"}`
            : `${count} nested ${count === 1 ? "value" : "values"}`;
      row.innerHTML = `
        <span class="font-mono text-xs px-2 py-1 border border-transparent metadata-label">${this.escapeHtml(key)}</span>
        <span class="flex-1 text-xs text-gray-500 py-1">${summary} — edit in RAW mode.</span>
        <input type="hidden" data-nested-field="${this.escapeHtml(key)}" value="${this.escapeHtml(JSON.stringify(value))}">
        ${this.removeButtonHtml()}
      `;
      container.appendChild(row);
      return;
    }

    row.innerHTML = `
      <input type="text"
             value="${this.escapeHtml(key)}"
             placeholder="field_name"
             class="font-mono text-xs px-2 py-1 border border-gray-300 metadata-label"
             data-custom-key>
      ${this.multilineFieldHtml(
        value,
        'placeholder="value" class="flex-1 font-mono text-xs px-2 py-1 border border-gray-300" data-custom-value',
      )}
      ${this.removeButtonHtml()}
    `;

    container.appendChild(row);

    // Focus the key input
    const keyInput = row.querySelector("[data-custom-key]");
    if (keyInput) {
      keyInput.focus();
    }
  }

  // ========== POST TYPE HANDLING ==========

  getFieldsForType(postType) {
    if (!postType || !this.postTypesValue) return [];

    const typeConfig = this.postTypesValue[postType];
    if (!typeConfig) return [];

    return (typeConfig.metadata_fields || []).map((field) => field.name);
  }

  handlePostTypeChange(event) {
    const newType = event.target.value;
    this.updateFieldVisibility(newType);
    // Don't notify on initial load - only when user actually changes something
  }

  setupPostTypeListener() {
    const postTypeField = this.element.querySelector(
      '[data-metadata-field="post_type"]',
    );

    if (postTypeField) {
      // Remove old listener if exists
      if (this.postTypeHandler) {
        postTypeField.removeEventListener("change", this.postTypeHandler);
      }

      this.postTypeHandler = this.handlePostTypeChange.bind(this);
      postTypeField.addEventListener("change", this.postTypeHandler);

      // Always run on load to set initial field visibility
      this.handlePostTypeChange({ target: postTypeField });
    }
  }

  setupPostTypeListener() {
    const postTypeField = this.element.querySelector(
      '[data-metadata-field="post_type"]',
    );

    if (postTypeField) {
      // Remove old listener if exists
      if (this.postTypeHandler) {
        postTypeField.removeEventListener("change", this.postTypeHandler);
      }

      this.postTypeHandler = this.handlePostTypeChange.bind(this);
      postTypeField.addEventListener("change", this.postTypeHandler);

      // Always run on load to set initial field visibility
      this.handlePostTypeChange({ target: postTypeField });
    }
  }

  // ========== PODCAST CONFIG AUTO-POPULATION ==========

  setupPodcastListener() {
    const podcastField = this.element.querySelector(
      '[data-metadata-field="podcast"]',
    );

    if (podcastField) {
      // Remove old listener if exists
      if (this.podcastHandler) {
        podcastField.removeEventListener("change", this.podcastHandler);
      }

      this.podcastHandler = this.handlePodcastChange.bind(this);
      podcastField.addEventListener("change", this.podcastHandler);
    }
  }

  handlePodcastChange(event) {
    const selectedPodcast = event.target.value;
    if (!selectedPodcast || !this.podcastConfigsValue[selectedPodcast]) return;

    const podcastConfig = this.podcastConfigsValue[selectedPodcast];

    // Auto-populate explicit if not already set
    const explicitField = this.element.querySelector(
      '[data-metadata-field="explicit"]',
    );
    if (explicitField && (!explicitField.value || explicitField.value === "")) {
      explicitField.value =
        podcastConfig.explicit !== undefined
          ? String(podcastConfig.explicit)
          : "false";
    }

    // Do NOT auto-fill author from podcast config — leave it blank so the
    // podcast.yml author is used as a fallback at render time. Only clear
    // it if it was previously auto-filled with the site default author.
    const authorField = this.element.querySelector(
      '[data-metadata-field="author"]',
    );
    if (authorField && authorField.value === this.defaultAuthorValue) {
      authorField.value = "";
    }

    this._notifyMetadataChange();
  }

  // ========== POST TYPE HANDLING ==========

  // Update visibility of all fields based on current post type
  updateFieldVisibility(postType) {
    const typeSpecificFields = this.getFieldsForType(postType);
    const visibleFields = [...this.coreFieldNames, ...typeSpecificFields];

    // Hide/show existing fields based on new type
    const allRows = this.fieldsContainerTarget.querySelectorAll(
      ".metadata-field-row",
    );

    allRows.forEach((row) => {
      const fieldName = row.dataset.fieldName;
      if (!fieldName) return;

      // Show if it's a visible field, or if it's a custom field (not in knownFields)
      if (
        visibleFields.includes(fieldName) ||
        !this.knownFieldsValue[fieldName]
      ) {
        row.style.display = "";
      } else {
        // Hide and clear value for type-specific fields that no longer apply
        row.style.display = "none";
        const input = row.querySelector("[data-metadata-field]");
        if (input) {
          if (input.tagName === "SELECT") {
            input.selectedIndex = 0;
          } else {
            input.value = "";
          }
        }
      }
    });

    // Add missing type-specific fields — except ones the type only offers
    // (auto_add: false in Post::POST_TYPES, e.g. a podcast's video): those
    // stay in + Add Field until the post has a value for them.
    const offeredOnly = new Set(
      (this.postTypesValue?.[postType]?.metadata_fields || [])
        .filter((field) => field.auto_add === false)
        .map((field) => field.name),
    );
    typeSpecificFields.forEach((fieldName) => {
      const existingRow = this.fieldsContainerTarget.querySelector(
        `.metadata-field-row[data-field-name="${fieldName}"]`,
      );

      if (!existingRow && offeredOnly.has(fieldName)) return;

      // An empty one left by the old auto-add (most podcasts have
      // video: ""): off the form and back into + Add Field. Not marked
      // removed, so a save leaves the file's value exactly as it was.
      if (existingRow && offeredOnly.has(fieldName)) {
        const input = existingRow.querySelector("[data-metadata-field]");
        if (input && !input.value.trim() && document.activeElement !== input) {
          existingRow.remove();
          return;
        }
      }

      if (!existingRow && this.knownFieldsValue[fieldName]) {
        // Field doesn't exist - add it with default value if applicable
        const config = this.knownFieldsValue[fieldName];

        // Determine default value based on field
        const defaultValue = (() => {
          if (fieldName === "author" && config.default_from_config) {
            return this.defaultAuthorValue;
          }
          if (fieldName === "episode_type") {
            return "full";
          }
          if (fieldName === "podcast") {
            // Leave blank — `podcast:` is optional. A podcast post with no
            // value renders on the site but doesn't appear in any RSS feed
            // (matches Substack's "local-only" podcast pattern). Auto-
            // selecting the first option misled imports of episodes that
            // were intentionally never in a feed into looking connected.
            return "";
          }
          return "";
        })();

        this.addKnownFieldToForm(fieldName, defaultValue);
        this.attachChangeListeners();

        // Set up podcast listener when field is added (but don't trigger yet)
        if (fieldName === "podcast") {
          this.setupPodcastListener();
        }
      } else if (existingRow) {
        // Field exists but was hidden - show it
        existingRow.style.display = "";
        existingRow.classList.remove("hidden");
      }
    });

    // AFTER all fields are added, trigger podcast config population
    const podcastField = this.element.querySelector(
      '[data-metadata-field="podcast"]',
    );
    if (podcastField && podcastField.value) {
      // Trigger population from podcast config
      this.handlePodcastChange({ target: podcastField });
    }

    // The type's fields were added and hidden above without touching
    // + Add Field, so a podcast's duration was offered beside its own row.
    this.syncWithRebuiltRows();
  }

  // ========== CHANGE NOTIFICATION ==========

  attachChangeListeners() {
    this.element
      .querySelectorAll(
        "[data-metadata-field], [data-custom-key], [data-custom-value]",
      )
      .forEach((input) => {
        input.removeEventListener("input", this.notifyMetadataChange);
        input.removeEventListener("change", this.notifyMetadataChange);
        input.addEventListener("input", this.notifyMetadataChange);
        input.addEventListener("change", this.notifyMetadataChange);
      });

    if (this.hasYamlTextareaTarget) {
      this.yamlTextareaTarget.removeEventListener(
        "input",
        this.notifyMetadataChange,
      );
      this.yamlTextareaTarget.addEventListener(
        "input",
        this.notifyMetadataChange,
      );
    }
  }

  _notifyMetadataChange() {
    // Don't notify during initialization
    if (this.isInitializing || this.isProgrammaticChange) {
      return;
    }

    const finalYaml = this.isYamlView
      ? this.yamlTextareaTarget.value
      : this.formToYaml();

    this.finalInputTarget.value = finalYaml;

    const event = new CustomEvent("metadata:changed", {
      detail: { yaml: finalYaml },
    });
    document.dispatchEvent(event);
  }

  // ========== MEDIA DURATION AUTO-POPULATION ==========

  setupMediaDurationListeners() {
    // Watch audio and video fields
    const audioField = this.element.querySelector(
      '[data-metadata-field="audio"]',
    );
    const videoField = this.element.querySelector(
      '[data-metadata-field="video"]',
    );

    if (audioField) {
      audioField.addEventListener("blur", (e) =>
        this.handleMediaFieldChange(e),
      );
    }

    if (videoField) {
      videoField.addEventListener("blur", (e) =>
        this.handleMediaFieldChange(e),
      );
    }

    // Check on initial load if duration should be visible
    this.updateDurationFieldVisibility();
  }

  // ========== IMAGE IN HEADER ==========

  setupImageInHeaderListener() {
    if (this.resourceTypeValue !== "post") return;

    const imageField = this.element.querySelector(
      '[data-metadata-field="image"]',
    );
    if (!imageField) return;

    // Delay initial check until after initialization so DOM rows are settled
    setTimeout(() => {
      this.updateImageInHeaderVisibility(imageField.value);
    }, 150);

    imageField.addEventListener("input", (e) => {
      this.updateImageInHeaderVisibility(e.target.value);
    });

    imageField.addEventListener("blur", (e) => {
      this.updateImageInHeaderVisibility(e.target.value);
    });
  }

  updateImageInHeaderVisibility(imageValue) {
    const row = this.fieldsContainerTarget.querySelector(
      '.metadata-field-row[data-field-name="image_in_header"]',
    );

    if (imageValue && imageValue.trim().length > 0) {
      // Image is set — show the field, adding it if not present
      if (row) {
        row.style.display = "";
      } else if (this.knownFieldsValue["image_in_header"]) {
        this._addKnownFieldByName("image_in_header", "false");
      }
    } else {
      // Image is blank — hide the field only if it has no saved value
      if (row) {
        const hasValue = this.originalMetadataValue["image_in_header"] != null;
        if (!hasValue) row.style.display = "none";
      }
    }
  }

  // ========== PRODUCT GROUP → VARIANT / PRIMARY ==========

  // variant + primary only matter for grouped products, so they surface only
  // once `group` has a value (mirrors the image → image_in_header pattern).
  setupGroupListener() {
    if (this.resourceTypeValue !== "product") return;

    const groupField = this.element.querySelector(
      '[data-metadata-field="group"]',
    );
    if (!groupField) return;

    setTimeout(() => {
      this.updateGroupFieldsVisibility(groupField.value);
    }, 150);

    groupField.addEventListener("input", (e) => {
      this.updateGroupFieldsVisibility(e.target.value);
    });
    groupField.addEventListener("blur", (e) => {
      this.updateGroupFieldsVisibility(e.target.value);
    });
  }

  updateGroupFieldsVisibility(groupValue) {
    const hasGroup = groupValue && groupValue.trim().length > 0;
    const defaults = { variant: "", primary: "false" };

    ["variant", "primary"].forEach((name) => {
      const row = this.fieldsContainerTarget.querySelector(
        `.metadata-field-row[data-field-name="${name}"]`,
      );
      if (hasGroup) {
        if (row) {
          row.style.display = "";
        } else if (this.knownFieldsValue[name]) {
          this._addKnownFieldByName(name, defaults[name]);
        }
      } else if (row) {
        // Hide only if the field has no saved value.
        const hasValue = this.originalMetadataValue[name] != null;
        if (!hasValue) row.style.display = "none";
      }
    });
  }

  // ========== STATUS / PUBLISH HANDLING ==========

  // When the user changes the status select to 'published' from 'draft'
  // or 'unlisted', open the publish modal instead of letting the change
  // sit in the form. The modal's confirm path will save & publish in
  // one round trip. Cancel reverts the select back.
  setupStatusListener() {
    const statusField = this.element.querySelector(
      '[data-metadata-field="status"]',
    );
    if (!statusField) return;

    this._previousStatus = statusField.value || "draft";

    if (this.statusChangeHandler) {
      statusField.removeEventListener("change", this.statusChangeHandler);
    }
    this.statusChangeHandler = this.handleStatusChange.bind(this);
    statusField.addEventListener("change", this.statusChangeHandler);
  }

  handleStatusChange(event) {
    const newValue = event.target.value;
    const oldValue = this._previousStatus;

    const isPublishingTransition =
      newValue === "published" &&
      (oldValue === "draft" || oldValue === "unlisted");

    if (isPublishingTransition) {
      this._pendingStatusRevert = {
        element: event.target,
        previousValue: oldValue,
      };
      // Hand off to editor controller, which owns the modal.
      document.dispatchEvent(
        new CustomEvent("metadata-editor:publish-requested", { bubbles: true }),
      );
    }

    // Track latest value so subsequent changes compare correctly.
    this._previousStatus = newValue;
  }

  setupPublishModalListeners() {
    this.boundPublishCancel = this.handlePublishModalCancelled.bind(this);
    this.boundPublishConfirm = this.handlePublishModalConfirmed.bind(this);
    document.addEventListener(
      "publish-modal:cancelled",
      this.boundPublishCancel,
    );
    document.addEventListener(
      "publish-modal:confirmed",
      this.boundPublishConfirm,
    );
  }

  handlePublishModalCancelled() {
    if (this._pendingStatusRevert) {
      // Modal was opened via a status-select change — revert the select
      // back to what it was before the user changed it.
      const { element, previousValue } = this._pendingStatusRevert;
      element.value = previousValue;
      this._previousStatus = previousValue;
      this._pendingStatusRevert = null;
    } else {
      // Modal was opened via the Publish button on content with no status
      // field. Explicitly set status to 'draft' so the field becomes
      // present in the file and the intent is unambiguous.
      const statusField = this.element.querySelector(
        '[data-metadata-field="status"]',
      );
      if (statusField && !statusField.value) {
        statusField.value = "draft";
        statusField.dispatchEvent(new Event("change", { bubbles: true }));
      }
    }
  }

  handlePublishModalConfirmed() {
    // The publish actually went through — no revert needed. Update our
    // tracked previous value so a follow-up status change compares
    // against 'published'.
    this._previousStatus = "published";
    this._pendingStatusRevert = null;
  }

  handleMediaFieldChange(event) {
    const mediaPath = event.target.value.trim();

    if (mediaPath === "") {
      // Media removed - hide duration field
      this.updateDurationFieldVisibility();
      return;
    }

    // Media path entered - fetch duration
    this.fetchAndPopulateDuration(mediaPath);
  }

  async fetchAndPopulateDuration(mediaPath) {
    try {
      // A file is read in the browser; a YouTube link is looked up on the
      // server (media_duration.js).
      const formatted = await mediaDuration(mediaPath);

      // Mark as programmatic change to avoid triggering save warning
      this.isProgrammaticChange = true;

      // Populate duration field
      const durationField = this.element.querySelector(
        '[data-metadata-field="duration"]',
      );

      if (durationField) {
        durationField.value = formatted;
        this._notifyMetadataChange();
      } else {
        // Duration field doesn't exist - add it
        this.addDurationField(formatted);
      }

      // Reset flag after a short delay
      setTimeout(() => {
        this.isProgrammaticChange = false;
      }, 100);
    } catch (error) {
      // Nothing to read (not a media file, or YouTube didn't say): leave
      // the field for the writer to fill in.
      console.warn("Couldn't get a duration:", error.message);
    }
  }

  formatDuration(seconds) {
    const hours = Math.floor(seconds / 3600);
    const minutes = Math.floor((seconds % 3600) / 60);
    const secs = seconds % 60;

    return `${String(hours).padStart(2, "0")}:${String(minutes).padStart(2, "0")}:${String(secs).padStart(2, "0")}`;
  }

  addDurationField(durationValue) {
    // Check if duration field is in known fields but not rendered
    if (!this.knownFieldsValue["duration"]) return;

    // Add the duration field with the value
    const container = this.fieldsContainerTarget;
    const config = this.knownFieldsValue["duration"];

    const row = document.createElement("div");
    row.className = "metadata-field-row flex items-start gap-2";
    row.dataset.fieldName = "duration";

    row.innerHTML = `
        <label class="font-mono text-xs px-2 py-1 text-gray-700 metadata-label flex-shrink-0 pt-1.5">
          duration:
        </label>
        <input type="text"
               id="metadata-field-duration"
               name="metadata_fields[duration]"
               value="${durationValue}"
               class="flex-1 font-mono text-xs px-2 py-1 border border-gray-300 bg-gray-200 text-gray-600"
               data-metadata-field="duration"
               placeholder="${config.hint || ""}"
               readonly>
        ${this.removeButtonHtml(true)}
      `;

    // Insert in correct position
    const insertBefore = this.findInsertionPoint("duration");
    if (insertBefore) {
      container.insertBefore(row, insertBefore);
    } else {
      container.appendChild(row);
    }

    // Remove from "Add Field" menu if present
    this.addFieldMenuTarget
      .querySelector('[data-available-field="duration"]')
      ?.remove();

    this._notifyMetadataChange();
  }

  updateDurationFieldVisibility() {
    const audioField = this.element.querySelector(
      '[data-metadata-field="audio"]',
    );
    const videoField = this.element.querySelector(
      '[data-metadata-field="video"]',
    );
    // Scoped to rows: the + Add Field buttons carry data-field-name too, and
    // the menu sits above the rows, so a bare lookup found the button.
    const durationRow = this.fieldsContainerTarget.querySelector(
      '.metadata-field-row[data-field-name="duration"]',
    );

    const hasMedia =
      audioField?.value.trim() || videoField?.value.trim() ? true : false;

    if (!hasMedia && durationRow) {
      // No media - remove duration field
      durationRow.remove();

      // Add back to menu if not already there
      if (
        !this.addFieldMenuTarget.querySelector(
          '[data-available-field="duration"]',
        )
      ) {
        this.restoreFieldToMenu("duration");
      }

      this._notifyMetadataChange();
    }
  }
}
