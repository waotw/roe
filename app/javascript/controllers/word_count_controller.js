import { Controller } from "@hotwired/stimulus"

// The live word count in the editor's tab strip (editor.yml `word_count`).
//
// Reads #content-textarea rather than the live editor: the live editor writes
// every change back to the textarea and fires `input` on it, so one source
// covers the live, source and plain textarea modes alike. Kept apart from the
// editor controllers on purpose — it only listens.
//
// Counts the words a reader sees, not the markdown: link addresses, images,
// HTML tags and comments, footnote markers, {: .class} attributes and the
// settings inside Roe-anji blocks (```card, ```collection …) are left out.
// Ordinary code blocks count — they're on the page.
const ROE_BLOCKS = /^(`{3,}|~{3,})\s*(collection|card|gallery|form|button|search)\b[^\n]*\n[\s\S]*?^\1[^\S\n]*$/gim
// "well-known", "it's", "e.g" and "1,284" are one word each.
const WORD = /[\p{L}\p{N}]+(?:['’.\-][\p{L}\p{N}]+|,\p{N}+)*/gu

export function countWords(markdown) {
  const text = String(markdown || "")
    .replace(ROE_BLOCKS, " ")
    .replace(/^(`{3,}|~{3,}).*$/gm, " ")          // code fences and their language
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/!\[[^\]]*\]\([^)]*\)/g, " ")        // images
    .replace(/\[([^\]]*)\]\([^)]*\)/g, "$1")       // [text](url) → text
    .replace(/\[\[[^\]]*\]\]/g, " ")               // [[pages/about]]
    .replace(/\[\^[^\]]+\]:?/g, " ")               // footnote markers
    .replace(/\{:[^}]*\}/g, " ")                   // {: .class}
    .replace(/<[^>]+>/g, " ")                      // HTML tags
    .replace(/https?:\/\/\S+/g, " ")               // bare addresses
  return (text.match(WORD) || []).length
}

export default class extends Controller {
  connect() {
    this.format = new Intl.NumberFormat()
    this.schedule = this.schedule.bind(this)
    document.addEventListener("input", this.schedule)
    document.addEventListener("markdown-editor:ready", this.schedule)
    this.update()
  }

  disconnect() {
    document.removeEventListener("input", this.schedule)
    document.removeEventListener("markdown-editor:ready", this.schedule)
    clearTimeout(this.timer)
  }

  // Counting a long post on every keystroke is wasted work; a short pause
  // still reads as live.
  schedule(event) {
    if (event?.type === "input" && event.target?.id !== "content-textarea") return
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.update(), 150)
  }

  update() {
    const textarea = document.getElementById("content-textarea")
    if (!textarea) return
    const count = countWords(textarea.value)
    // COPY: editor word count
    this.element.textContent = `${this.format.format(count)} ${count === 1 ? "word" : "words"}`
  }
}
