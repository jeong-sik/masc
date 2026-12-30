import type { DraftBlockBody, InlineSpan } from './artifact-drafts'
import { isRecord } from '../lib/type-guards'

export function inlineSpansToText(spans: readonly InlineSpan[]): string {
  return spans.map((s) => (s.kind === 'mention' ? `@${s.keeper}` : s.text)).join('')
}

function everyItem<T>(sent: unknown, stored: readonly T[], matches: (input: unknown, value: T) => boolean): boolean {
  return Array.isArray(sent) && sent.length === stored.length && stored.every((item, i) => matches(sent[i], item))
}

function sameInline(sent: unknown, stored: readonly InlineSpan[]): boolean {
  // The service resolves names in author text into mention spans. When the
  // caller supplied spans, their kinds matter too. Adjacent text is coalesced.
  if (typeof sent === 'string') return sent === inlineSpansToText(stored)
  if (!Array.isArray(sent)) return false
  const normalized: InlineSpan[] = []
  for (const part of sent) {
    if (!isRecord(part)) return false
    if (part.kind === 'mention' && typeof part.keeper === 'string') {
      normalized.push({ kind: 'mention', keeper: part.keeper })
    } else if (part.kind === 'text' && typeof part.text === 'string') {
      if (!part.text) continue
      const last = normalized.at(-1)
      if (last?.kind === 'text') normalized[normalized.length - 1] = { kind: 'text', text: last.text + part.text }
      else normalized.push({ kind: 'text', text: part.text })
    } else return false
  }
  return stored.length === normalized.length && stored.every((span, index) => {
    const expected = normalized[index]
    return span.kind === 'text'
      ? expected?.kind === 'text' && span.text === expected.text
      : expected?.kind === 'mention' && span.keeper === expected.keeper
  })
}

/** Compare a non-merged saved block to the actual insertion or update.
 * Author input and decoded content have different representations. */
export function confirmsAuthorBody(sent: unknown, stored: DraftBlockBody): boolean {
  if (!isRecord(sent) || sent.kind !== stored.kind) return false
  switch (stored.kind) {
    case 'paragraph':
    case 'quote':
      return sameInline(sent.text, stored.text)
    case 'heading':
      return sent.level === stored.level && sameInline(sent.text, stored.text)
    case 'callout':
      return sent.tone === stored.tone && sameInline(sent.text, stored.text)
    case 'toggle':
      return sameInline(sent.summary, stored.summary)
    case 'bullets':
    case 'numbered':
      return everyItem(sent.items, stored.items, sameInline)
    case 'checklist':
      return everyItem(sent.items, stored.items, (item, value) =>
        isRecord(item) && item.checked === value.checked && sameInline(item.text, value.text))
    case 'table':
      return everyItem(sent.header, stored.header, sameInline)
        && everyItem(sent.rows, stored.rows, (row, cells) => everyItem(row, cells, sameInline))
    case 'code': {
      const language = typeof sent.language === 'string' ? sent.language.trim() || null : sent.language ?? null
      return language === stored.language && sent.text === stored.text
    }
    case 'math':
      return sent.text === stored.text
    case 'media':
      return sent.attachment === stored.attachment && sameInline(sent.caption ?? '', stored.caption)
    case 'youtube':
      return sent.id === stored.id && (sent.start_sec ?? null) === stored.start_sec
    case 'divider':
      return true
  }
}
