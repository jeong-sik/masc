import { currentSessionEpoch } from '../../core/auth'
import { KEEPER_TOOL_CALL_LIMIT, readKeeperToolCalls } from './keeper-tool-calls-read'
import { readPersonalCalls } from './connector-personal'
import type { TimelineSource } from './connector-timeline-model'
import { readConnectorCalls, TAIL_READ_WIDTH, type KeeperCalls } from './connector-timeline-read'
import { SAME_INSTANT } from './connector-timeline-unread'

/** A Keeper's connector calls older than its newest page. */
export interface EarlierCalls {
  readonly name: string
  readonly rows: KeeperCalls['rows']
  /** Every connector call from here to the newest page, or to the end of the
   *  list, is read. In Unix seconds. */
  readonly from: number
  readonly failed: boolean
  readonly warning?: string
  /** The log keeps no call of any Keeper from before this. */
  readonly keptFrom?: number
  /** The log lost calls from somewhere before this. */
  readonly lostUntil?: number
}

type ReadRange = (source: TimelineSource, from: number, until: number, signal: AbortSignal) => Promise<KeeperCalls>

/** The connector calls of a period, through the same decoding as the newest page. */
export const readCallRange = (personal: boolean): ReadRange => async (source, from, until, signal) => {
  const range = { kind: 'calls', keeper: source.name, from, until } as const
  let page: KeeperCalls = { name: source.name, rows: [], failed: true }
  await readConnectorCalls([source], KEEPER_TOOL_CALL_LIMIT, signal, read => { page = read },
    (name, limit, ctrl) => readKeeperToolCalls(name, limit, ctrl, range), undefined,
    personal ? (own, limit, ctrl) => readPersonalCalls(own, limit, ctrl, range) : undefined)
  return page
}

/** Extends the newest pages back to the moment the list shows. The newest page
 *  of a busy Keeper can end within the hour, and most of it is calls of other
 *  tools. Only the connected services' calls are read here. A list that ends
 *  earlier, at `ending`, is read from there: nothing after it is shown. */
export function earlierCalls(signal: AbortSignal, sources: readonly TimelineSource[], pages: ReadonlyMap<string, KeeperCalls>,
  read: ReadRange, publish: (calls: EarlierCalls) => void, ending = Infinity) {
  const epoch = currentSessionEpoch()
  const calls = new Map<string, EarlierCalls>()
  for (const { name } of sources) {
    const page = pages.get(name)
    if (page?.full && !page.failed && page.from !== undefined) {
      calls.set(name, { name, rows: [], from: Math.min(page.from, ending), failed: false })
    }
  }
  const reading = new Set<string>()
  let wanted = Infinity
  let chosen: (source: TimelineSource) => boolean = () => true
  async function extend(source: TimelineSource, held: EarlierCalls) {
    const from = wanted
    let page: KeeperCalls
    try {
      page = await read(source, from, held.from + SAME_INSTANT, signal)
    } catch {
      page = { name: source.name, rows: [], failed: true }
    }
    if (signal.aborted || currentSessionEpoch() !== epoch) return
    // Nothing says there were no calls before the log begins.
    const reached = page.failed ? held.from
      : Math.min(held.from, page.full ? page.from ?? held.from : page.keptFrom ?? from)
    // A full page that gets no further would be read for ever.
    const stuck = page.full === true && reached >= held.from
    const known = new Set([...pages.get(source.name)?.rows ?? [], ...held.rows].map(row => row.id))
    const next: EarlierCalls = {
      name: source.name, rows: [...held.rows, ...page.rows.filter(row => !known.has(row.id))],
      from: reached, failed: page.failed === true || stuck, warning: page.warning ?? held.warning,
      keptFrom: page.keptFrom ?? held.keptFrom, lostUntil: held.lostUntil ?? (page.lost ? held.from : undefined),
    }
    calls.set(source.name, next)
    publish(next)
  }
  function pump() {
    for (const source of sources) {
      if (reading.size >= TAIL_READ_WIDTH || signal.aborted) return
      const held = calls.get(source.name)
      if (!held || held.failed || held.from <= Math.max(wanted, held.keptFrom ?? -Infinity) || reading.has(source.name) || !chosen(source)) continue
      reading.add(source.name)
      void extend(source, held).finally(() => {
        reading.delete(source.name)
        pump()
      })
    }
  }
  return {
    want(from: number, choose: (source: TimelineSource) => boolean) {
      wanted = from
      chosen = choose
      pump()
    },
  }
}
