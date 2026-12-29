// Deterministic fact-fidelity verification against a design's `brief`.
// Extracts concrete factual tokens (external URLs, email addresses, phone
// numbers, and explicit currency prices) from rendered page text and flags any
// concrete entity on the page that does not appear in `brief`.
// Specimen sheets and elements marked with `data-meant="brief: ..."` are ignored.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { bodyOf } from './compose.ts'
import { MARK, MEANT } from './expand.ts'
import { meantIn } from './eyes/meant.ts'
import { attributeOf, isElement, isText, nodesOf, pageOf } from './tree.ts'

export type BriefTokenKind = 'url' | 'email' | 'phone' | 'price'

export interface BriefToken {
  readonly kind: BriefTokenKind
  readonly raw: string
  /** Canonical comparison key so formatting variants (e.g. ₩12,000 vs 12,000원, +82-10-... vs 010-...) match. */
  readonly key: string
  readonly at?: string
}

export interface BriefFinding extends BriefToken {
  readonly say: string
}

interface Span { readonly start: number; readonly end: number }

const URL_RE = /https?:\/\/[^\s"'<>()[\]{}]+/gi
const EMAIL_RE = /(?<![\w.+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}(?![A-Za-z0-9.-])/g
// International (+CC ...), Korean landline/mobile/VoIP (02/010/031/070...), Korean 8-digit (1588-1234), and US/CA 3-3-4.
// Deliberately excludes ISO dates like 2026-12-27 (4-2-2) and clock times like 09:00-18:00.
const PHONE_RE = /(?:\+\d{1,3}(?:[\s.-]?\(?\d{1,4}\)?){2,4})|(?<!\d)(?:\(?0(?:2|[13-9]\d)\)?[\s.-]?\d{3,4}[\s.-]\d{4}|1[568]\d{2}-\d{4}|\(\d{3}\)\s*\d{3}[\s.-]\d{4}|\d{3}-\d{3}-\d{4})(?!\d)/g
const WON_PREFIX_RE = /₩\s*(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?(?:\s*(?:만\s*|천\s*)?원)?/g
const FOREIGN_PRICE_RE = /[$€¥]\s*(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?/g
const SUFFIX_WON_RE = /(?<![\d,])(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?\s*(?:만\s*|천\s*)?원/g

const TRAILING_PUNCT = /[.,;:!?)'"\]》」』”’]+$/

const overlaps = (spans: readonly Span[], start: number, end: number): boolean =>
  spans.some(s => start < s.end && end > s.start)

function normalizeUrl(raw: string): { readonly cleaned: string; readonly key: string } {
  const cleaned = raw.replace(TRAILING_PUNCT, '')
  try {
    const parsed = new URL(cleaned)
    const path = parsed.pathname.replace(/\/+$/, '')
    return { cleaned, key: `url:${parsed.protocol.toLowerCase()}//${parsed.host.toLowerCase()}${path}${parsed.search}` }
  } catch {
    return { cleaned, key: `url:${cleaned.toLowerCase().replace(/\/+$/, '')}` }
  }
}

function normalizePhone(raw: string): string | undefined {
  const digits = raw.replace(/\D/g, '')
  if (raw.startsWith('+')) {
    if (digits.length < 8 || digits.length > 15) return undefined
    if (digits.startsWith('82') && digits.length >= 10 && digits.length <= 12) return `phone:0${digits.slice(2)}`
    if (digits.startsWith('1') && digits.length === 11) return `phone:${digits.slice(1)}`
    return `phone:${digits}`
  }
  if (digits.length < 8 || digits.length > 11) return undefined
  return `phone:${digits}`
}

function normalizePrice(raw: string): string | undefined {
  const trimmed = raw.trim()
  let currency: 'KRW' | 'USD' | 'EUR' | 'JPY'
  if (trimmed.startsWith('$')) currency = 'USD'
  else if (trimmed.startsWith('€')) currency = 'EUR'
  else if (trimmed.startsWith('¥')) currency = 'JPY'
  else if (trimmed.startsWith('₩') || trimmed.endsWith('원')) currency = 'KRW'
  else return undefined

  const numMatch = /(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d+))?/.exec(trimmed)
  if (!numMatch) return undefined
  const base = Number.parseFloat(numMatch[0].replaceAll(',', ''))
  if (!Number.isFinite(base)) return undefined
  const mult = currency === 'KRW' ? (trimmed.includes('만') ? 10_000 : trimmed.includes('천') ? 1_000 : 1) : 1
  const amount = Number((base * mult).toFixed(2))
  return `price:${currency}:${amount}`
}

/** Pure deterministic extraction of concrete factual tokens from plain text. */
export function extractFactualTokens(text: string, at?: string): readonly BriefToken[] {
  const tokens: BriefToken[] = [], spans: Span[] = []
  const place = at === undefined ? {} : { at }

  for (const m of text.matchAll(URL_RE)) {
    const start = m.index, { cleaned, key } = normalizeUrl(m[0])
    if (!cleaned) continue
    spans.push({ start, end: start + cleaned.length })
    tokens.push({ kind: 'url', raw: cleaned, key, ...place })
  }

  for (const m of text.matchAll(EMAIL_RE)) {
    const start = m.index, raw = m[0], end = start + raw.length
    if (overlaps(spans, start, end)) continue
    spans.push({ start, end })
    tokens.push({ kind: 'email', raw, key: `email:${raw.toLowerCase()}`, ...place })
  }

  for (const m of text.matchAll(PHONE_RE)) {
    const start = m.index, raw = m[0].trim(), end = start + m[0].length
    if (overlaps(spans, start, end)) continue
    const key = normalizePhone(raw)
    if (!key) continue
    spans.push({ start, end })
    tokens.push({ kind: 'phone', raw, key, ...place })
  }

  for (const re of [WON_PREFIX_RE, FOREIGN_PRICE_RE, SUFFIX_WON_RE]) {
    for (const m of text.matchAll(re)) {
      const start = m.index, raw = m[0].trim(), end = start + m[0].length
      if (overlaps(spans, start, end)) continue
      const key = normalizePrice(raw)
      if (!key) continue
      spans.push({ start, end })
      tokens.push({ kind: 'price', raw, key, ...place })
    }
  }

  return tokens
}

const SKIP_TAGS = new Set(['script', 'style', 'noscript', 'template', 'title', 'defs'])
const BLOCK_TAGS = new Set([
  'address', 'article', 'aside', 'blockquote', 'body', 'dd', 'details', 'dialog', 'div', 'dl', 'dt',
  'fieldset', 'figcaption', 'figure', 'footer', 'form', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header',
  'hr', 'li', 'main', 'nav', 'ol', 'p', 'pre', 'section', 'summary', 'table', 'tbody', 'td', 'tfoot',
  'th', 'thead', 'tr', 'ul',
])

function isBriefExempt(node: Tree.Element): boolean {
  const own = attributeOf(node, 'data-meant')
  if (own !== undefined && meantIn(own)?.kinds.includes('brief')) return true
  const held = attributeOf(node, MEANT)
  if (held !== undefined) {
    try {
      const parsed: unknown = JSON.parse(held)
      if (Array.isArray(parsed) && parsed.some(item => typeof item === 'string' && meantIn(item)?.kinds.includes('brief'))) {
        return true
      }
    } catch { /* ignore malformed attribute */ }
  }
  return false
}

const ENDS_IN_WORD = /[\p{L}\p{N}]$/u, BEGINS_WITH_WORD = /^[\p{L}\p{N}]/u
/** A raised number points to a note, and a lowered one counts something. The words around it go on without it. */
const isNote = (node: Tree.Element): boolean => /^su[bp]$/.test(node.tagName) && /^\s*\d+\s*$/.test([...nodesOf(node)].map(n => (isText(n) ? n.value : '')).join(''))

interface TextSegment { readonly text: string; readonly at: string | undefined }

function renderedSegments(html: string): readonly TextSegment[] {
  const root = bodyOf(pageOf(html))
  const segments: TextSegment[] = []
  let currentText = '', currentMark: string | undefined, holder: Tree.ParentNode | null = null

  const flush = () => {
    const cleaned = currentText.replace(/\s+/g, ' ').trim()
    if (cleaned) segments.push({ text: cleaned, at: currentMark })
    currentText = ''
    currentMark = undefined
  }

  const walk = (node: Tree.Node, nearestMark: string | undefined): void => {
    if (isText(node)) {
      if (currentMark === undefined && nearestMark !== undefined) currentMark = nearestMark
      // Two elements beside each other hold a word each, however they are laid out. What is one goes on at a sign, as in $, 49 and .99.
      if (node.parentNode !== holder && ENDS_IN_WORD.test(currentText) && BEGINS_WITH_WORD.test(node.value)) currentText += ' '
      holder = node.parentNode
      currentText += node.value
      return
    }
    if (!isElement(node)) return
    const tag = node.tagName
    if (SKIP_TAGS.has(tag)) return
    if (attributeOf(node, 'hidden') !== undefined || attributeOf(node, 'aria-hidden') === 'true') return
    const style = attributeOf(node, 'style') ?? ''
    if (/display\s*:\s*none/i.test(style) || /visibility\s*:\s*hidden/i.test(style)) return
    if (isBriefExempt(node)) {
      flush()
      return
    }
    if (isNote(node)) return
    if (tag === 'br') {
      currentText += '\n'
      return
    }

    const mark = attributeOf(node, MARK) ?? nearestMark
    const isBlock = BLOCK_TAGS.has(tag)
    if (isBlock) flush()
    for (const child of node.childNodes) walk(child, mark)
    if (isBlock) flush()
  }

  walk(root, undefined)
  flush()
  return segments
}

/**
 * Compares concrete factual entities rendered in `html` against `brief`.
 * Returns findings for entities present on the page that do not appear in `brief`.
 * Empty `brief`, specimen sheets, and `data-meant="brief: ..."` subtrees produce no findings.
 */
export function checkBriefFidelity(
  html: string,
  brief: string,
  options: { readonly specimen?: boolean } = {},
): readonly BriefFinding[] {
  if (options.specimen || !brief.trim()) return []
  const allowedKeys = new Set(extractFactualTokens(brief).map(t => t.key))
  const seen = new Set<string>()
  const findings: BriefFinding[] = []

  for (const segment of renderedSegments(html)) {
    for (const token of extractFactualTokens(segment.text, segment.at)) {
      if (allowedKeys.has(token.key) || seen.has(token.key)) continue
      seen.add(token.key)
      const where = token.at ? ` at ${token.at}` : ''
      findings.push({
        ...token,
        say: `unbriefed ${token.kind} "${token.raw}"${where} is not in the brief (add it to the brief, remove it, or mark with data-meant="brief: ...")`,
      })
    }
  }

  return findings
}
