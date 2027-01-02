import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch } from '../../core/auth'
import { apiGet } from '../../core/transport'
import type { ReceiptHead } from './connector-activity-read'
import type { TimelineFilters } from './connector-timeline-model'
import {
  countStep, decodeReceiptCounts, SAME_INSTANT, stretchKey, withoutRead,
  type ReceiptCount, type Stretch, type StretchRead, type UnreadReceipts,
} from './connector-timeline-unread'
import { activityPath, decodeActivity, type Receipt, type WebhookVisibility } from './external-activity'

/** What the folded list shows, in Unix seconds. */
export interface ListReach {
  /** As far back as it is read and counted. Absent while nothing is read. */
  readonly from?: number
  /** Its newest moment, when a chosen date ends it. */
  readonly until?: number
  /** The time one page of its lines covers. */
  readonly span: number
  readonly filters: TimelineFilters
  /** The receipts that are not read can be counted under these choices. */
  readonly counted: boolean
}

interface Counted {
  readonly tail: Receipt
  readonly until?: number
  readonly from: number
  readonly counts: readonly ReceiptCount[]
}

interface Refused {
  readonly tail: Receipt
  readonly from: number
  readonly until: number
}

const none: ReadonlyMap<string, StretchRead> = new Map()
const unasked: StretchRead = { entries: [], pending: false, failed: false }

/** The receipts behind the newest pages: how many there are, as far back as the
 *  list shows, and the records of each stretch someone opens.
 *
 *  A webhook can arrive thousands of times in one stretch, so the server counts
 *  them. Counting visits every row, so each answer covers one page of lines. */
export function useUnreadReceipts({ first, tail, failed }: ReceiptHead, loaded: readonly Receipt[],
  visibility: WebhookVisibility, personal: boolean, reach?: ListReach) {
  const path = activityPath(personal)
  const ending = reach?.until
  const [counted, setCounted] = useState<Counted | null>(null)
  const [refused, setRefused] = useState<Refused | null>(null)
  const own = counted && counted.tail === tail && counted.until === ending ? counted : null
  const ceiling = tail ? Math.min(tail.ts, ending ?? Infinity) : undefined
  const upper = own?.from ?? ceiling
  const floor = reach?.from
  const needed = !!tail && !!reach?.counted && floor !== undefined && upper !== undefined && upper > floor
  const from = needed ? Math.max(0, countStep(Math.max(floor, upper - reach.span))) : undefined
  // Receipts of the tail's own instant can stand behind it.
  const until = own?.from ?? (tail ? ending !== undefined && ending <= tail.ts ? ending : tail.ts + SAME_INSTANT : undefined)
  // The same period is not asked for again by itself once its count was refused.
  const turnedDown = !!refused && refused.tail === tail && refused.from === from && refused.until === until
  // Once the list needs another one, it may ask for this one afresh.
  if (refused && !turnedDown) setRefused(null)
  const due = needed && !turnedDown
  useEffect(() => {
    if (!due || from === undefined || until === undefined || !tail) return
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    const refuse = () => setRefused({ tail, from, until })
    const current = () => !controller.signal.aborted && currentSessionEpoch() === epoch
    // A period that ends before the page does needs no cursor, and with one the
    // server would go through everything between the two again.
    const query = new URLSearchParams({ webhooks: visibility, from: String(from), until: String(until),
      ...(until > tail.ts && { before: tail.id }) })
    void apiGet(`${path}/counts?${query}`, { signal: controller.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      decode: raw => decodeReceiptCounts(raw, { from, until }) }).then(result => {
      if (!current()) return
      if (!result.ok) return refuse()
      setCounted(old => ({ tail, until: ending, from,
        counts: [...(old && old.tail === tail && old.until === ending ? old.counts : []), ...result.value] }))
    }, () => { if (current()) refuse() })
    return () => controller.abort()
  }, [due, tail, ending, path, visibility, from, until])

  // A refreshed page can follow a change of access. Drop what was read before it.
  const [read, setRead] = useState<{ readonly of: unknown; readonly stretches: ReadonlyMap<string, StretchRead> }>({ of: undefined, stretches: none })
  const stretches = first !== undefined && read.of === first ? read.stretches : none
  const scope = useRef<{ readonly signal: AbortSignal; readonly reading: Set<string> } | null>(null)
  // An open stretch asks again from its own effect, which runs before this
  // component's. The new scope has to stand by then.
  useLayoutEffect(() => {
    const controller = new AbortController()
    scope.current = { signal: controller.signal, reading: new Set() }
    return () => { controller.abort(); scope.current = null }
  }, [first, path, visibility])
  const tailAt = tail?.ts
  const readStretch = useCallback((stretch: Stretch, channelsOnly: boolean) => {
    const active = scope.current
    const key = stretchKey(stretch, channelsOnly)
    const held = stretches.get(key) ?? unasked
    if (!active || tailAt === undefined || held.next === null || active.reading.has(key)) return
    active.reading.add(key)
    const epoch = currentSessionEpoch()
    const publish = (change: (held: StretchRead) => StretchRead) => {
      if (active.signal.aborted || currentSessionEpoch() !== epoch) return
      setRead(old => {
        const known = old.of === first ? old.stretches : none
        return { of: first, stretches: new Map(known).set(key, change(known.get(key) ?? unasked)) }
      })
    }
    publish(old => ({ ...old, pending: true, failed: false }))
    const until = Math.min(stretch.until, tailAt + SAME_INSTANT)
    const query = new URLSearchParams({ webhooks: channelsOnly ? 'hidden' : visibility,
      from: String(stretch.from), until: String(until), ...(held.next && { before: held.next }) })
    const seen = new Set(held.entries.map(entry => entry.id))
    const decode = (raw: unknown) => {
      const page = decodeActivity(raw)
      if (page.entries.some(entry => entry.ts < stretch.from || entry.ts >= until || seen.has(entry.id))) {
        throw new Error('요청한 시간대의 수발신이 아닙니다.')
      }
      return page
    }
    const fail = () => publish(old => ({ ...old, pending: false, failed: true }))
    void apiGet(`${path}?${query}`, { signal: active.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode })
      .then(result => result.ok
        ? publish(old => ({ entries: [...old.entries, ...result.value.entries], next: result.value.next, pending: false, failed: false }))
        : fail(), fail)
      .finally(() => active.reading.delete(key))
  }, [first, tailAt, path, visibility, stretches])

  const entries = useMemo(() => {
    if (!reach || !stretches.size) return loaded
    const byId = new Map(loaded.map(entry => [entry.id, entry]))
    for (const stretch of stretches.values()) for (const entry of stretch.entries) if (!byId.has(entry.id)) byId.set(entry.id, entry)
    return [...byId.values()]
  }, [reach, loaded, stretches])
  const unread = useMemo<UnreadReceipts>(() => {
    if (!tail) {
      const all = tail === null ? -Infinity : Infinity
      return { counts: [], countedFrom: all, readFrom: all, stretches }
    }
    return { counts: own ? withoutRead(own.counts, tail, entries) : [], countedFrom: own?.from ?? tail.ts,
      readFrom: tail.ts, stretches, read: readStretch }
  }, [tail, own, entries, stretches, readStretch])
  return {
    entries, unread,
    /** The server did not count them. */
    refused: turnedDown, retry: () => setRefused(null),
    /** Nothing more about the receipts will change the lines the list shows. */
    settled: failed || tail === null || (!!tail && !due),
  }
}
