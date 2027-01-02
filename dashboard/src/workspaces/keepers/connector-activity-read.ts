import { useCallback, useEffect, useMemo, useState } from 'react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch } from '../../core/auth'
import { apiGet } from '../../core/transport'
import {
  activityPath, decodeActivity, decodeChannelPage, decodeLinkedPage, isChannel, receiptPrecedes,
  type ActivityPage, type Receipt, type WebhookVisibility,
} from './external-activity'

interface Request {
  readonly before: string | null
}
interface History extends ActivityPage {
  readonly source: string
  readonly wireSource: string | null
  readonly pending: Request | null
  readonly failed: Request | null
}

type ReceiptSource = WebhookVisibility | { readonly fromId: string }

function firstPage(source: string): History {
  return { source, wireSource: null, entries: [], next: null, pending: { before: null }, failed: null }
}

function restart(source: string): History {
  return { ...firstPage(source), pending: null, failed: { before: null } }
}

function withCursor(path: string, before?: string | null) {
  return before ? path + (path.includes('?') ? '&' : '?') + new URLSearchParams({ before }) : path
}

interface ChannelBoundary {
  readonly last?: Receipt
  readonly seen: ReadonlySet<string>
  readonly invalidate: () => void
}

// A null view cancels the channel-only continuation. Its parent is the
// authorized mixed page that supplied the starting cursor.
function useActivityPages(view: ReceiptSource | null, personal: boolean, boundary?: ChannelBoundary) {
  const start = boundary?.last
  const fromId = typeof view === 'string' ? null : view?.fromId ?? null
  const channelsOnly = view === 'hidden'
  const query = new URLSearchParams()
  if (fromId !== null) query.set('from_id', fromId)
  else if (typeof view === 'string' && view !== 'all') query.set('webhooks', view)
  const base = activityPath(personal) + (query.size ? '?' + query.toString() : '')
  const source = view === null ? '' : withCursor(base, start?.id)
  const [history, setHistory] = useState<History>(() => firstPage(source))
  if (history.source !== source) setHistory(firstPage(source))
  const pending = source ? history.pending : null
  useEffect(() => {
    if (!pending) return
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    const current = () => !controller.signal.aborted && currentSessionEpoch() === epoch
    const path = withCursor(base, pending.before ?? start?.id)
    const failed = (discard = false) => {
      if (!current()) return
      setHistory(old => {
        if (old.pending !== pending) return old
        return discard ? restart(source)
          : { ...old, pending: null, failed: pending }
      })
    }
    const decode = (raw: unknown) => {
      if (fromId !== null) return decodeLinkedPage(raw)
      const page = channelsOnly ? decodeChannelPage(raw, boundary?.seen) : decodeActivity(raw)
      return { ...page, wireSource: null }
    }
    void apiGet(path, { signal: controller.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode })
      .then(result => {
        if (!current()) return
        if (!result.ok) {
          const { status, kind } = result.error
          // A removed cursor or lost access invalidates both windows. A
          // transient failure can retry from the last accepted receipt.
          if (status === 400 || status === 401 || status === 403 || status === 404) {
            boundary?.invalidate()
            return failed(true)
          }
          return failed(fromId !== null && kind === 'decode')
        }
        setHistory(old => {
          if (old.pending !== pending) return old
          const page = result.value
          if (pending.before === null) {
            const first = page.entries[0]
            if (fromId !== null && first?.id !== fromId) return restart(source)
            if (start && first && !receiptPrecedes(start, first)) return restart(source)
            return { source, ...page, pending: null, failed: null }
          }
          if (fromId !== null && page.entries.length && page.wireSource !== old.wireSource) return restart(source)
          const seen = new Set(old.entries.map(e => e.id))
          const last = old.entries.at(-1)
          const first = page.entries[0]
          if ((fromId !== null || channelsOnly) && first && (!last || !receiptPrecedes(last, first))) {
            return fromId !== null ? restart(source) : { ...old, pending: null, failed: pending }
          }
          if (!last || page.entries.some(entry => entry.ts > last.ts || seen.has(entry.id))) {
            return { ...old, pending: null, failed: pending }
          }
          return { ...old, entries: [...old.entries, ...page.entries], next: page.next, pending: null, failed: null }
        })
      }, () => failed())
    return () => controller.abort()
  }, [pending, source, base, start, boundary, fromId, channelsOnly])

  const refresh = useCallback(() => setHistory(firstPage(source)), [source])
  const requestMore = useCallback(() => setHistory(old => {
    if (old.pending || (!old.failed && !old.next)) return old
    return { ...old, pending: old.failed ?? { before: old.next }, failed: null }
  }), [])
  const { entries, next, failed } = history
  const first = entries[0]
  const invalidate = useCallback(() => setHistory(old =>
    old.source === source && old.entries[0] === first ? restart(source) : old), [source, first])
  return { entries, next, pending, failed, requestMore, refresh, invalidate, slackMentionChecks: history.slackMentionChecks }
}

export function useReceiptHistory(fromId: string, personal: boolean) {
  return useActivityPages({ fromId }, personal)
}

/** The newest receipts on the list, whichever older ones were read besides. */
export interface ReceiptHead {
  readonly first?: Receipt
  /** The last of them, when the server holds older ones. Null when it holds
   *  none, undefined while no page is read. */
  readonly tail?: Receipt | null
  /** The first page could not be read. */
  readonly failed: boolean
}

export type ChannelSelection = 'none' | 'only' | 'mixed'

// Keep the original mixed cursor while seeking older messages. Adding
// Webhook to a messenger selection resumes mixed pagination. Newly loaded
// mixed rows may then overlap the separate channel continuation.
export function useTimelineActivity(visibility: WebhookVisibility, personal: boolean, selection: ChannelSelection) {
  const mixed = useActivityPages(visibility, personal)
  const [prefix, setPrefix] = useState<readonly Receipt[]>()
  // A refresh replaces the first row. A terminal mixed page must still
  // retain messages that arrived after the original Webhook-only page.
  const eligible = selection !== 'none' && visibility !== 'hidden'
  const initial = !eligible ? undefined
    : prefix && prefix[0] === mixed.entries[0] ? prefix
    : mixed.next && mixed.entries.some(row => row.service === 'webhook') ? mixed.entries : undefined
  if (prefix !== initial) setPrefix(initial)
  const boundary = useMemo(() => initial && ({
    last: initial.filter(row => isChannel(row.service)).at(-1),
    seen: new Set(initial.map(row => row.id)),
    invalidate: mixed.invalidate,
  }), [initial, mixed.invalidate])
  const older = useActivityPages(boundary ? 'hidden' : null, personal, boundary)
  const head: ReceiptHead = {
    first: mixed.entries[0], failed: !!mixed.failed && !mixed.entries.length,
    tail: mixed.next !== null ? mixed.entries.at(-1) : mixed.entries.length || (!mixed.pending && !mixed.failed) ? null : undefined,
  }
  const entries = useMemo(() => {
    if (!boundary || !older.entries.length) return mixed.entries
    const loaded = new Set(mixed.entries.map(row => row.id))
    return [...mixed.entries, ...older.entries.filter(row => !loaded.has(row.id))]
  }, [boundary, mixed.entries, older.entries])
  if (!boundary) return { ...mixed, head }
  // A second burst of messages can itself span pages above the mixed
  // cursor. After the mixed history ends, only this gap needs paging.
  const channelTail = older.entries.at(-1)
  const initialTail = initial?.at(-1)
  const gap = channelTail && initialTail && receiptPrecedes(channelTail, initialTail)
  const followMixed = mixed.next ? selection === 'mixed' : !gap
  const nextPage = mixed.failed || (followMixed && !older.failed) ? mixed : older
  return { ...nextPage, entries, pending: mixed.pending ?? older.pending, refresh: mixed.refresh,
    slackMentionChecks: mixed.slackMentionChecks, head }
}
