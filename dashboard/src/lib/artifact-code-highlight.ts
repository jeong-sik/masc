/**
 * Token colours for `pre > code.language-*` blocks in an HTML artifact.
 * The preview is a sandboxed srcdoc with no scripts, so the spans are written
 * into the document before the iframe reads it. The colours are in
 * ./artifact-foundation/elements.css.
 */

import {
  parseCodeLanguageTag,
  tokenClassName,
  tokenizeCodeLines,
  type CodeToken,
} from '../components/common/code-highlighter'
import { FOUNDATION_STYLE_ATTR } from './artifact-theme-tokens'

const LANGUAGE_CLASS_RE = /(?:^|\s)language-(\S+)/i
const PAINT_DECL_RE = /(?:^|;)\s*(?:color|background(?:-color|-image)?)\s*:/i
const CSS_COMMENT_RE = /\/\*[\s\S]*?\*\//g
const CSS_RULE_RE = /([^{}]+)\{([^{}]*)\}/g

/** Selectors of the author's rules that set a text or background colour. */
function authorPaintSelectors(doc: Document): string[] {
  const selectors: string[] = []
  for (const style of doc.querySelectorAll('style')) {
    if (style.hasAttribute(FOUNDATION_STYLE_ATTR)) continue
    const css = (style.textContent ?? '').replace(CSS_COMMENT_RE, '')
    for (const [, prelude = '', body = ''] of css.matchAll(CSS_RULE_RE)) {
      if (PAINT_DECL_RE.test(body)) selectors.push(prelude.slice(prelude.lastIndexOf(';') + 1).trim())
    }
  }
  return selectors
}

function matchesSelector(element: Element, selector: string): boolean {
  try {
    return element.matches(selector)
  } catch {
    return false
  }
}

function tokenNode(doc: Document, token: CodeToken): Node {
  const className = tokenClassName(token.kind)
  if (className === null) return doc.createTextNode(token.text)
  const span = doc.createElement('span')
  span.className = `masc-${className}`
  span.textContent = token.text
  return span
}

/**
 * Colour each code block that names a language the dashboard lexes. A block
 * with its own markup is left alone, and so is one the author paints: the
 * theme's token colours may be unreadable on the author's background.
 */
export function highlightArtifactCode(doc: Document): void {
  if (doc.querySelector('link[rel~="stylesheet"]') !== null) return
  const painted = authorPaintSelectors(doc)
  const isPainted = (element: Element) =>
    PAINT_DECL_RE.test(element.getAttribute('style') ?? '')
    || painted.some((selector) => matchesSelector(element, selector))

  for (const code of doc.querySelectorAll('pre > code[class]')) {
    const pre = code.parentElement
    if (pre === null || code.firstElementChild !== null) continue
    const tag = LANGUAGE_CLASS_RE.exec(code.getAttribute('class') ?? '')?.[1]
    const language = tag === undefined ? null : parseCodeLanguageTag(tag.toLowerCase())
    if (language === null || isPainted(pre) || isPainted(code)) continue

    const source = code.textContent ?? ''
    const rows = tokenizeCodeLines(source, language)
    // The lexer must give the source back exactly; otherwise keep the text.
    if (rows.map((row) => row.map((token) => token.text).join('')).join('\n') !== source) continue

    code.textContent = ''
    rows.forEach((row, index) => {
      if (index > 0) code.appendChild(doc.createTextNode('\n'))
      for (const token of row) code.appendChild(tokenNode(doc, token))
    })
  }
}
