/**
 * MASC HTML Artifact Foundation Design System & Zero-JS Chart Preview Synthesizer.
 *
 * Bridges the active dashboard OKLCH theme tokens into sandboxed (`sandbox=""`)
 * HTML artifact previews via a low-precedence `@layer masc-foundation` stylesheet,
 * and synthesizes accessible inline `<svg>` previews for semantic
 * `<figure data-masc-chart="column|bar|line|pie">` data tables.
 *
 * Invariants:
 * - Zero network requests (`fetch`, `url(...)`, external fonts/CDNs are never emitted).
 * - Never mutates stored or copied artifact bytes (`doc.content` stays raw).
 * - The CSS and token defaults live in ./artifact-foundation/. The server's shared-link
 *   view (lib/server/server_artifact_foundation.ml) builds its stylesheet from the same files.
 * - Always preserves a leading `<!DOCTYPE html>\n` (or existing doctype + `\n`).
 * - Honors `<html data-masc-foundation="off">` opt-out without modification.
 * - Idempotent across repeated calls.
 */


import { highlightArtifactCode } from './artifact-code-highlight'
import { htmlTemplateContents, keepLeadingNewlines } from './artifact-html-dom'
import { enhanceMascChartFigures } from './artifact-masc-charts'
import { rescueDarkThemeSvgTextContrast } from './artifact-svg-contrast'
import {
  FOUNDATION_STYLE_ATTR,
  FOUNDATION_STYLE_VERSION,
  buildFoundationStylesheet,
  readArtifactFoundationTheme,
  shouldApplyFoundationElementTheme,
  type ArtifactFoundationTheme,
} from './artifact-theme-tokens'

export {
  readArtifactFoundationTheme,
  type ArtifactColorScheme,
  type ArtifactFoundationTheme,
} from './artifact-theme-tokens'
export {
  parseMascChartTable,
  type MascChartData,
  type MascChartKind,
  type MascChartSeries,
} from './artifact-masc-charts'

function serializeDoctype(doctype: DocumentType | null): string {
  if (!doctype) return '<!DOCTYPE html>\n'
  if (doctype.publicId) {
    const sys = doctype.systemId ? ` "${doctype.systemId}"` : ''
    return `<!DOCTYPE ${doctype.name} PUBLIC "${doctype.publicId}"${sys}>\n`
  }
  if (doctype.systemId) {
    return `<!DOCTYPE ${doctype.name} SYSTEM "${doctype.systemId}">\n`
  }
  return `<!DOCTYPE ${doctype.name}>\n`
}

const DASHBOARD_STYLE_NONCE_META = 'meta[property="csp-nonce"]'

/**
 * The style nonce of this answer of the dashboard page, from the
 * `<meta property="csp-nonce">` the server puts in its head (the name Vite's
 * own loader reads). Undefined where the page has none: the dev server and
 * tests send no content security policy, so no sheet needs one.
 */
export function readDashboardStyleNonce(
  doc: Document | undefined = typeof document !== 'undefined' ? document : undefined,
): string | undefined {
  const meta = doc?.querySelector<HTMLMetaElement>(DASHBOARD_STYLE_NONCE_META)
  if (!meta) return undefined
  // A browser hides the attribute once the page has a policy; the property keeps it.
  const nonce = meta.nonce || meta.getAttribute('nonce') || ''
  return nonce === '' ? undefined : nonce
}

// A preview is an iframe srcdoc, and a srcdoc document runs under the policy
// of the dashboard page. That policy lets in a <style> only when it carries the
// nonce of the page's answer, so every sheet of the document gets it: the
// foundation's and the author's own, in HTML, in SVG, and in the content of a
// <template> (a declarative shadow root), which querySelectorAll does not enter.
function applyStyleNonce(root: Document | DocumentFragment, nonce: string): void {
  for (const styleEl of root.querySelectorAll('style')) {
    styleEl.setAttribute('nonce', nonce)
  }
  for (const content of htmlTemplateContents(root)) {
    applyStyleNonce(content, nonce)
  }
}

function serializeDocument(doc: Document, htmlEl: HTMLElement): string {
  keepLeadingNewlines(doc)
  return serializeDoctype(doc.doctype) + htmlEl.outerHTML
}

/** A document that has all it needs, for an iframe `srcdoc`: nothing is added but the nonce on its sheets. */
export function withStyleNonce(rawHtml: string, styleNonce: string | undefined): string {
  if (styleNonce === undefined) return rawHtml
  const parsed = new DOMParser().parseFromString(rawHtml, 'text/html')
  applyStyleNonce(parsed, styleNonce)
  return serializeDocument(parsed, parsed.documentElement)
}

export interface PreparedArtifactHtmlPreview {
  readonly html: string
  readonly colorPreserving: boolean
}

/**
 * Returns true when a prepared HTML preview was emitted in color-preserving mode
 * (no `color-scheme:` declaration inside the injected foundation `<style>` block).
 */
export function isColorPreservingArtifactPreview(preparedHtml: string): boolean {
  if (!preparedHtml || typeof DOMParser === 'undefined') return false
  const parsed = new DOMParser().parseFromString(preparedHtml, 'text/html')
  const foundation = parsed.head?.querySelector(`style[${FOUNDATION_STYLE_ATTR}]`)
    ?? parsed.querySelector(`style[${FOUNDATION_STYLE_ATTR}]`)
  if (!foundation) return false
  return !/color-scheme\s*:/i.test(foundation.textContent ?? '')
}

/**
 * Single-pass HTML artifact preview preparation returning both the serialized
 * document HTML and whether the preview stayed in author color-preserving mode.
 */
export function prepareArtifactHtmlPreviewWithMeta(
  rawHtml: string,
  theme?: ArtifactFoundationTheme,
  styleNonce?: string,
): PreparedArtifactHtmlPreview {
  if (typeof DOMParser === 'undefined') {
    return { html: rawHtml, colorPreserving: false }
  }

  const parsed = new DOMParser().parseFromString(rawHtml, 'text/html')
  const htmlEl = parsed.documentElement
  if (!htmlEl) return { html: rawHtml, colorPreserving: false }

  const preference = htmlEl.getAttribute('data-masc-foundation')?.toLowerCase()
  if (preference?.trim() === 'off') {
    if (styleNonce === undefined) return { html: rawHtml, colorPreserving: false }
    applyStyleNonce(parsed, styleNonce)
    return { html: serializeDocument(parsed, htmlEl), colorPreserving: false }
  }

  const activeTheme = theme ?? readArtifactFoundationTheme()
  const applyElementTheme = shouldApplyFoundationElementTheme(parsed)
  // Match the root selector in components.css, including its exact attribute values.
  const surfaces = htmlEl.hasAttribute('data-masc-surfaces') && (preference === 'on' || preference === 'theme')
  const cssText = buildFoundationStylesheet(activeTheme, applyElementTheme, surfaces)

  let head = parsed.head
  if (!head) {
    head = parsed.createElement('head')
    htmlEl.insertBefore(head, htmlEl.firstChild)
  }

  const existingStyles = Array.from(
    parsed.querySelectorAll(`style[${FOUNDATION_STYLE_ATTR}]`),
  )
  let foundationStyle = existingStyles[0] ?? null
  for (let i = 1; i < existingStyles.length; i += 1) {
    existingStyles[i]!.remove()
  }
  if (!foundationStyle) {
    foundationStyle = parsed.createElement('style')
    foundationStyle.setAttribute(FOUNDATION_STYLE_ATTR, FOUNDATION_STYLE_VERSION)
  }
  foundationStyle.textContent = cssText
  if (head.firstChild !== foundationStyle) {
    head.insertBefore(foundationStyle, head.firstChild)
  }

  enhanceMascChartFigures(parsed)
  if (applyElementTheme) highlightArtifactCode(parsed)
  if (applyElementTheme && activeTheme.colorScheme === 'dark') {
    rescueDarkThemeSvgTextContrast(parsed)
  }
  if (styleNonce !== undefined) applyStyleNonce(parsed, styleNonce)

  return {
    html: serializeDocument(parsed, htmlEl),
    colorPreserving: !applyElementTheme,
  }
}

/**
 * The document an HTML artifact preview shows: the foundation sheet and
 * synthesized charts added to `rawHtml`. With `styleNonce`, every `<style>`
 * carries it, as the dashboard page's policy requires of a preview; a
 * download is prepared without one.
 */
export function prepareArtifactHtmlPreview(
  rawHtml: string,
  theme?: ArtifactFoundationTheme,
  styleNonce?: string,
): string {
  return prepareArtifactHtmlPreviewWithMeta(rawHtml, theme, styleNonce).html
}
