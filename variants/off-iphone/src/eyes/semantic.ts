// Semantic accessibility facts read from the rendered DOM inside the browser.
// Self-contained (zero runtime imports) so `page.run` serializes it via `readPage.uses`.
import type { SemanticA11y, SemanticHeading, UnlabelledControl } from '../a11y.ts'
import type { Inside } from './inside.ts'

export function readSemanticA11y(tools: Inside): SemanticA11y {
  const { shown, hidden, placeOf } = tools
  const NON_LABELLED_INPUT = /^(hidden|submit|reset|button|image)$/i
  const HEADING_TAG = /^h([1-6])$/
  const unlabelledControls: UnlabelledControl[] = []
  const headings: SemanticHeading[] = []
  let hasMainLandmark = false

  for (const e of document.body.querySelectorAll('*')) {
    if (e.closest('svg, template, script, style, noscript, [aria-hidden="true"]')) continue
    if (!shown(e) || hidden(e)) continue
    const tag = e.localName
    const role = (e.getAttribute('role') ?? '').trim().toLowerCase()

    if (tag === 'main' || role === 'main') hasMainLandmark = true

    const headingMatch = HEADING_TAG.exec(tag)
    if (headingMatch) {
      headings.push({ level: Number(headingMatch[1]), at: placeOf(e), text: (e.textContent ?? '').replace(/\s+/g, ' ').trim() })
    } else if (role === 'heading') {
      const level = Number(e.getAttribute('aria-level') ?? '2')
      if (Number.isInteger(level) && level >= 1 && level <= 6) {
        headings.push({ level, at: placeOf(e), text: (e.textContent ?? '').replace(/\s+/g, ' ').trim() })
      }
    }

    const control = e instanceof HTMLInputElement || e instanceof HTMLSelectElement || e instanceof HTMLTextAreaElement ? e : null
    if (control && (!(control instanceof HTMLInputElement) || !NON_LABELLED_INPUT.test(control.type))) {
      const ariaLabel = (control.getAttribute('aria-label') ?? '').trim()
      const labelledByIds = (control.getAttribute('aria-labelledby') ?? '').trim().split(/\s+/).filter(Boolean)
      const hasLabelledBy = labelledByIds.some(id => (document.getElementById(id)?.textContent ?? '').trim().length > 0)
      const titleAttr = (control.getAttribute('title') ?? '').trim()
      const labels = control.labels ? [...control.labels] : []
      const hasAssociatedLabel = labels.some(l => (l.textContent ?? '').trim().length > 0 || (l.getAttribute('aria-label') ?? '').trim().length > 0)
      const enclosing = control.closest('label')
      const hasEnclosingLabel = !!enclosing && ((enclosing.textContent ?? '').trim().length > 0 || (enclosing.getAttribute('aria-label') ?? '').trim().length > 0)
      if (!ariaLabel && !hasLabelledBy && !titleAttr && !hasAssociatedLabel && !hasEnclosingLabel) {
        const entry: UnlabelledControl = control instanceof HTMLInputElement
          ? { tag, type: control.type || 'text', at: placeOf(control) }
          : { tag, at: placeOf(control) }
        unlabelledControls.push(entry)
      }
    }
  }

  return { unlabelledControls, headings, hasMainLandmark }
}
