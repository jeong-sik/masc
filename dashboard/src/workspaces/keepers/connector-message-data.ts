import { decodeAttachmentRef, type AttachmentRef } from '../../api/attachments'
import { isRecord } from '../../lib/type-guards'
import type { ChatChartBlock, ChatChartSeries } from '../../types/core'
import { sanitizeConnectorLabel, sanitizeConnectorText } from './connector-safe-text'

export interface ReceiptCell {
  readonly value: string
  readonly numeric: boolean
  readonly muted?: true
}

export interface ReceiptTable {
  readonly t: 'table'
  readonly head: readonly ReceiptCell[]
  readonly rows: readonly (readonly ReceiptCell[])[]
}

export type ReceiptBlock =
  | ChatChartBlock
  | ReceiptTable
  | { readonly t: 'ul'; readonly items: readonly string[] }
  | { readonly t: 'callout'; readonly text: string; readonly severity: 'info' | 'warn' | 'bad' | null }
  | { readonly t: 'p' | 'h4'; readonly text: string }
  | { readonly t: 'link' | 'image'; readonly label: string; readonly url: string }
  | { readonly t: 'code'; readonly text: string; readonly label: string }

export interface UnavailableMedia {
  readonly name: string
  readonly status: 'read_failed' | 'unavailable'
}

export interface ReceiptDocument {
  readonly context?: { readonly kind: 'thread' | 'conversation'; readonly id: string }
  readonly blocks?: readonly ReceiptBlock[]
  readonly media?: readonly AttachmentRef[]
  readonly unavailableMedia?: readonly UnavailableMedia[]
}

const label = (x: unknown) => typeof x === 'string' ? sanitizeConnectorLabel(x) ?? '' : ''
// Code indentation and TSV delimiters must survive display and copying.
export const receiptLines = (s: string) => s.replace(/\r\n?/g, '\n').replace(/[^\t\n]+/g, sanitizeConnectorText)
// Text blocks are escaped on the server. Undo only its single layer and
// hand React a text node, never a fragment of HTML.
const entities: Record<string, string> = {
  '&amp;': '&', '&lt;': '<', '&gt;': '>', '&quot;': '"', '&#39;': "'",
}
function plain(s: string) {
  return receiptLines(s.replace(/&(?:amp|lt|gt|quot|#39);/g, key => entities[key]!))
}

function cell(value: unknown): ReceiptCell | null {
  if (typeof value === 'string') return { value: receiptLines(value), numeric: false }
  if (!isRecord(value) || typeof value.v !== 'string') return null
  return {
    value: receiptLines(value.v), numeric: value.num === true,
    ...(value.muted === true && { muted: true as const }),
  }
}

function table(raw: Record<string, unknown>): ReceiptTable | null {
  if (!Array.isArray(raw.head) || !raw.head.length || !Array.isArray(raw.rows)) return null
  const head: ReceiptCell[] = []
  const rows: ReceiptCell[][] = []
  for (const v of raw.head) {
    const parsed = cell(v)
    if (!parsed) return null
    head.push(parsed)
  }
  for (const row of raw.rows) {
    if (!Array.isArray(row) || row.length !== head.length) return null
    const values: ReceiptCell[] = []
    for (const v of row) {
      const parsed = cell(v)
      if (!parsed) return null
      values.push(parsed)
    }
    rows.push(values)
  }
  return { t: 'table', head, rows }
}

function chart(raw: Record<string, unknown>): ChatChartBlock | null {
  if (!Array.isArray(raw.series) || !raw.series.length || typeof raw.title !== 'string') return null
  const kind = raw.type ?? 'line'
  if (kind !== 'line' && kind !== 'area' && kind !== 'bar' && kind !== 'pie') return null
  if (raw.labels !== undefined && (!Array.isArray(raw.labels) || !raw.labels.every(x => typeof x === 'string'))) return null
  const series: ChatChartSeries[] = []
  for (const line of raw.series) {
    if (!isRecord(line) || typeof line.label !== 'string' || !Array.isArray(line.values)
      || !line.values.length || !line.values.every(n => typeof n === 'number' && Number.isFinite(n))) return null
    // Preserve value positions. A missing point cannot shift later labels.
    const color = typeof line.color === 'string' && /^#[0-9a-f]{6}$/i.test(line.color) ? line.color : undefined
    series.push({ label: label(line.label), values: line.values, ...(color && { color }) })
  }
  return {
    t: 'chart', chartType: kind, title: label(raw.title), series,
    ...(Array.isArray(raw.labels) && { labels: raw.labels.map(label) }),
    ...(typeof raw.xLabel === 'string' && { xLabel: label(raw.xLabel) }),
    ...(typeof raw.yLabel === 'string' && { yLabel: label(raw.yLabel) }),
    ...(typeof raw.yMax === 'number' && Number.isFinite(raw.yMax) && { yMax: raw.yMax }),
  }
}

function block(value: unknown): ReceiptBlock | null {
  if (!isRecord(value)) return null
  switch (value.t) {
    case 'ul':
      return Array.isArray(value.items) && value.items.length && value.items.every(x => typeof x === 'string')
        ? { t: 'ul', items: value.items.map(plain) } : null
    case 'callout': {
      const severity = value.severity ?? null
      if (typeof value.text !== 'string'
        || (severity !== null && severity !== 'info' && severity !== 'warn' && severity !== 'bad')) return null
      return { t: 'callout', text: plain(value.text), severity }
    }
    case 'p':
    case 'h4':
      return typeof value.text === 'string' ? { t: value.t, text: plain(value.text) } : null
    case 'code':
      return typeof value.text === 'string' ? { t: 'code', label: label(value.label), text: receiptLines(value.text) } : null
    case 'image':
    case 'link': {
      if (typeof value.url !== 'string' || !URL.canParse(value.url)) return null
      const link = new URL(value.url)
      if ((link.protocol !== 'https:' && link.protocol !== 'http:') || link.username || link.password
        || link.search || link.hash) return null
      return { t: value.t, url: link.href, label: label(value.label) || link.hostname }
    }
    case 'chart': return chart(value)
    case 'table': return table(value)
    default: return null
  }
}

function mediaRef(value: unknown): AttachmentRef | null {
  if (!isRecord(value) || typeof value.id !== 'string' || typeof value.media_type !== 'string'
    || typeof value.bytes !== 'number' || !Number.isSafeInteger(value.bytes) || value.bytes < 0) return null
  // Allow only a local reference reconstructed from the canonical ID.
  // The attachment decoder also accepts URLs on other surfaces.
  return decodeAttachmentRef({
    id: value.id, filename: label(value.name), media_type: label(value.media_type), bytes: value.bytes,
  })
}

// Only a display name and a public state. Never pass these entries through
// the attachment decoder, even if a response also contains a stale URL.
function unavailableRef(value: unknown): UnavailableMedia | null {
  if (!isRecord(value) || typeof value.name !== 'string'
    || (value.status !== 'read_failed' && value.status !== 'unavailable')) return null
  return { name: label(value.name), status: value.status }
}

export function decodeReceiptDocument(raw: Record<string, unknown>, isId: (v: unknown) => v is string): ReceiptDocument {
  const key = raw.context
  const context = isRecord(key) && (key.kind === 'thread' || key.kind === 'conversation') && isId(key.id)
    ? { kind: key.kind, id: key.id } as const : undefined
  const blocks = Array.isArray(raw.blocks) ? raw.blocks.map(block).filter(x => x !== null) : []
  const unavailableMedia = Array.isArray(raw.unavailable_media)
    ? raw.unavailable_media.map(unavailableRef).filter(x => x !== null) : []
  const media = Array.isArray(raw.media) ? raw.media.map(mediaRef).filter(x => x !== null) : []
  return {
    ...(context && { context }),
    ...(blocks.length > 0 && { blocks }),
    ...(media.length > 0 && { media }),
    ...(unavailableMedia.length > 0 && { unavailableMedia }),
  }
}

export function receiptDocumentSearch(message: ReceiptDocument): string[] {
  const terms = (message.media ?? []).map(file => file.filename ?? '')
  for (const file of message.unavailableMedia ?? []) terms.push(file.name)
  for (const entry of message.blocks ?? []) {
    switch (entry.t) {
      case 'ul':
        for (const item of entry.items) terms.push(item)
        break
      case 'table':
        for (const header of entry.head) terms.push(header.value)
        for (const row of entry.rows) terms.push(row.map(v => v.value).join(' '))
        break
      case 'chart':
        terms.push(entry.title, entry.xLabel ?? '', entry.yLabel ?? '', ...(entry.labels ?? []))
        for (const line of entry.series) terms.push(line.label, line.values.join(' '))
        break
      case 'image':
      case 'link': terms.push(entry.label); break
      case 'p':
      case 'h4':
      case 'callout':
      case 'code': terms.push(entry.text); break
    }
  }
  return terms
}
