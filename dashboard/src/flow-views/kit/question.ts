/**
 * Fit a question in its flex column after its heading and controls take their
 * space. Let the browser wrap the actual text, including Korean and long links.
 * Only a changed question or layout needs measuring.
 */
export function fitQuestion(text: HTMLElement, sizes: readonly [number, ...number[]]): void {
  text.style.removeProperty('-webkit-line-clamp')
  for (const size of sizes) {
    text.style.fontSize = `${size}px`
    // Compare line boxes, not scrollHeight. Some fonts paint past a line
    // box even when the entire paragraph fits. Let the same flex column
    // lay out the full paragraph and then reserve room for its siblings.
    text.style.flexShrink = '0'
    const full = text.getBoundingClientRect().height
    text.style.removeProperty('flex-shrink')
    if (full <= text.getBoundingClientRect().height && text.scrollWidth <= text.clientWidth) return
  }

  // Keep whole lines at the smallest size. The card opens the full question.
  const line = Number.parseFloat(getComputedStyle(text).lineHeight)
  if (line > 0) {
    const lines = Math.max(1, Math.floor(text.getBoundingClientRect().height / line))
    text.style.setProperty('-webkit-line-clamp', String(lines))
  }
}
