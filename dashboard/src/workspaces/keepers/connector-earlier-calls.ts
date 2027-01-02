import { currentSessionEpoch } from '../../core/auth'
import { KEEPER_TOOL_CALL_LIMIT, readKeeperToolCalls } from './keeper-tool-calls-read'
import { readPersonalCalls } from './connector-personal'
import type { TimelineSource } from './connector-timeline-model'
import { readConnectorCalls, TAIL_READ_WIDTH, type KeeperCalls } from './connector-timeline-read'
import { SAME_INSTANT, type Stretch } from './connector-timeline-unread'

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
  /** As far back as an answer covered the log. Absent before the first one. */
  readonly answeredFrom?: number
  /** The periods read in which the log lost calls. */
  readonly lost: readonly Stretch[]
}

interface Extent {
  /** The end of the list, when a chosen date ends it. */
  readonly ending?: number
  readonly now?: number
  /** The answers say when the log begins. They keep it from everyone who sees
   *  only Keepers of their own. */
  readonly tellsStart?: boolean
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
  read: ReadRange, publish: (calls: EarlierCalls) => void,
  { ending = Infinity, now = Date.now() / 1000, tellsStart = true }: Extent = {}) {
  const epoch = currentSessionEpoch()
  const calls = new Map<string, EarlierCalls>()
  const start = (name: string, from: number) => calls.set(name, { name, rows: [], from: Math.min(from, ending), failed: false, lost: [] })
  for (const { name } of sources) {
    const page = pages.get(name)
    if (!page || page.failed) continue
    // The newest page answers for the whole log when it says calls were lost.
    // Only a period says whether they belong to what the list shows.
    if (page.lost) start(name, now)
    else if (page.full && page.from !== undefined) start(name, page.from)
  }
  const reading = new Set<string>()
  let wanted = Infinity
  let chosen: (source: TimelineSource) => boolean = () => true
  async function extend(source: TimelineSource, held: EarlierCalls) {
    const from = wanted
    const until = held.from + SAME_INSTANT
    const answer = async (start: number): Promise<KeeperCalls> => {
      try {
        return await read(source, start, until, signal)
      } catch {
        return { name: source.name, rows: [], failed: true }
      }
    }
    const page = await answer(from)
    // Nothing says there were no calls before the log begins.
    const reached = page.failed ? held.from
      : Math.min(held.from, page.full ? page.from ?? held.from : page.keptFrom ?? from)
    // A full page that gets no further would be read for ever.
    const stuck = page.full === true && reached >= held.from
    // A full page says calls were lost somewhere in the period that was asked
    // for, also where it did not reach. Its own part is asked about alone.
    const part = page.lost && page.full && !stuck ? await answer(reached) : page
    if (signal.aborted || currentSessionEpoch() !== epoch) return
    const known = new Set([...pages.get(source.name)?.rows ?? [], ...held.rows].map(row => row.id))
    const next: EarlierCalls = {
      name: source.name, rows: [...held.rows, ...page.rows.filter(row => !known.has(row.id))],
      from: reached, failed: page.failed === true || stuck, warning: page.warning ?? held.warning,
      keptFrom: page.keptFrom ?? held.keptFrom, answeredFrom: page.failed ? held.answeredFrom : reached,
      lost: (part.lost || part.failed) && reached < held.from ? [...held.lost, { from: reached, until: held.from }] : held.lost,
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
      // The log begins at one moment for everyone, and only a period says when.
      // Where no Keeper has older calls to read, the first one asks.
      const own = sources.filter(source => pages.has(source.name) && !pages.get(source.name)!.failed && choose(source))
      if (tellsStart && own[0] && !own.some(({ name }) => calls.has(name))) start(own[0].name, now)
      pump()
    },
  }
}
