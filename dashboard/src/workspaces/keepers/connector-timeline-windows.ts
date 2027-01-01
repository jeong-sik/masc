import { coordinate, minuteFormat } from './connector-timeline-columns'
import { outcomes } from './connector-timeline-labels'
import { rowKeeper, type TimelineRow } from './connector-timeline-model'
import type { WindowMinutes } from './connector-timeline-preferences'
import { itemForRow, leadingRow, type StreamItem } from './connector-timeline-turns'

/** The lines of one stretch of the local clock behind a single line. It holds
 *  the lines the list already has, turns and conversations included. */
export interface TimeWindow {
  readonly kind: 'window'
  readonly id: string
  readonly range: string
  readonly items: readonly StreamItem[]
  readonly rows: readonly TimelineRow[]
}

export interface TimelineLine {
  readonly item: StreamItem | TimeWindow
  /** The line belongs to the open window above it. */
  readonly nested: boolean
}

const itemRows = (item: StreamItem): readonly TimelineRow[] => item.kind === 'row' ? [item.row] : item.rows

/** Fold the lines that stand in the same stretch of the clock. A line stands
 *  where its leading row does, as the list places it. One line alone in its
 *  stretch, or one without a recorded time, stays as it is. */
export function timelineLines(items: readonly StreamItem[], minutes: WindowMinutes | undefined,
  isOpen: (span: TimeWindow) => boolean): TimelineLine[] {
  if (minutes === undefined) return items.map(item => ({ item, nested: false }))
  const stretches: { at: ReturnType<typeof coordinate>; items: StreamItem[] }[] = []
  for (const item of items) {
    const at = coordinate(leadingRow(item).instant, minutes * 60)
    const last = stretches.at(-1)
    if (last && last.at.wall === at.wall && last.at.offset === at.offset) last.items.push(item)
    else stretches.push({ at, items: [item] })
  }
  return stretches.flatMap<TimelineLine>(({ at, items: members }) => {
    if (at.wall === null || members.length === 1) return members.map(item => ({ item, nested: false }))
    const span: TimeWindow = {
      kind: 'window', id: `window:${minutes}:${at.start}`,
      range: [at.wall, at.wall + minutes * 60_000].map(ms => minuteFormat.format(ms)).join('–'),
      items: members, rows: members.flatMap(itemRows),
    }
    return [{ item: span, nested: false },
      ...(isOpen(span) ? members.map(item => ({ item, nested: true })) : [])]
  })
}

/** The line for a window's own ID or for a row. A row in a closed window is
 *  found at the window that holds it. */
export function lineFor(lines: readonly TimelineLine[], id: string) {
  const own = lines.findIndex(({ item }) => item.kind === 'window' ? item.id === id : itemForRow([item], id) === 0)
  return own >= 0 ? own : lines.findIndex(({ item }) => item.kind === 'window' && item.rows.some(row => row.id === id))
}

/** What the keyboard cursor and the result panel remember a line by. */
export const lineAnchor = ({ item }: TimelineLine) => item.kind === 'window' ? item.id : leadingRow(item).id

/** One kind of thing done through one service, and how many times. */
export interface Operation {
  readonly key: string
  readonly providerId: string
  readonly service: string
  readonly operation: string
  readonly count: number
}

// A decision's own operation is the tool or the question it was about.
function operationOf(row: TimelineRow): string {
  if (row.flow !== 'decision') return row.operation
  if (row.source !== 'asks') return outcomes[row.outcome]
  return row.outcome === 'withdrawn' ? outcomes.withdrawn : row.outcome === 'answered' ? '질문 답변' : '질문'
}

function tally(rows: readonly TimelineRow[], operation: (row: TimelineRow) => string): Operation[] {
  const byKey = new Map<string, Operation>()
  for (const row of rows) {
    const { providerId, providerLabel } = row.connection
    const name = operation(row)
    const key = JSON.stringify([providerId, name])
    byKey.set(key, { key, providerId, service: providerLabel, operation: name, count: (byKey.get(key)?.count ?? 0) + 1 })
  }
  return [...byKey.values()]
}

export const operations = (rows: readonly TimelineRow[]) => tally(rows, operationOf)

const mostFirst = (a: Operation, b: Operation) => b.count - a.count

// What one Keeper did, together by the service it went through.
function byService(rows: readonly TimelineRow[]) {
  const services = new Map<string, Operation[]>()
  for (const operation of operations(rows).sort(mostFirst)) {
    const own = services.get(operation.providerId)
    if (own) own.push(operation)
    else services.set(operation.providerId, [operation])
  }
  return [...services.values()]
}

// A line has room for a few services; the others share the last column.
const shownServices = 6

export interface WindowColumns {
  readonly services: readonly Pick<Operation, 'providerId' | 'service'>[]
  /** Some records went through a service without a column of its own. */
  readonly others: boolean
}

/** The services of every window, most used first. Each folded line counts them
 *  in this order, so one service stands in one column down the list. */
export function windowColumns(lines: readonly TimelineLine[]): WindowColumns {
  const services = tally(lines.flatMap(({ item }) => item.kind === 'window' ? item.rows : []), () => '').sort(mostFirst)
  return { services: services.slice(0, shownServices), others: services.length > shownServices }
}

/** What a window holds: the records of each column, and what each Keeper did.
 *  The Keeper of the newest record comes first. */
export function windowSummary({ rows }: TimeWindow, { services }: WindowColumns) {
  const keepers = new Map<string | null, TimelineRow[]>()
  for (const row of rows) {
    const keeper = rowKeeper(row)
    const own = keepers.get(keeper)
    if (own) own.push(row)
    else keepers.set(keeper, [row])
  }
  const counts = services.map(({ providerId }) => rows.filter(row => row.connection.providerId === providerId).length)
  return {
    counts,
    others: counts.reduce((left, count) => left - count, rows.length),
    keepers: Array.from(keepers, ([keeper, own]) => ({ keeper, did: byService(own) })),
    failed: rows.filter(row => row.outcome === 'failed').length,
    waiting: rows.filter(row => row.outcome === 'waiting').length,
  }
}
