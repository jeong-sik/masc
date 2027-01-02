import { coordinate, minuteFormat } from './connector-timeline-columns'
import { outcomes } from './connector-timeline-labels'
import { calendarDay, rowKeeper, type TimelineRow } from './connector-timeline-model'
import type { WindowMinutes } from './connector-timeline-preferences'
import { itemForRow, leadingRow, streamItems, type StreamItem } from './connector-timeline-turns'
import type { Gap, ReceiptCount, Stretch, Tallied } from './connector-timeline-unread'

/** The lines of one stretch of the local clock behind a single line. It holds
 *  the lines the list already has, turns and conversations included, and the
 *  number of receipts the list does not have yet. */
export interface TimeWindow extends Stretch {
  readonly kind: 'window'
  readonly id: string
  readonly range: string
  readonly instant: Date
  readonly day: string
  readonly items: readonly StreamItem[]
  readonly rows: readonly TimelineRow[]
  readonly unread: readonly ReceiptCount[]
}

export interface TimelineLine {
  readonly item: StreamItem | TimeWindow
  /** The line belongs to the open window above it. */
  readonly nested: boolean
  /** The line is an open window. */
  readonly open: boolean
}

/** When the stretch that holds a moment ends, in Unix seconds. */
export const stretchEnd = (seconds: number, minutes: WindowMinutes) =>
  coordinate(new Date(seconds * 1000), minutes * 60).start! / 1000 + minutes * 60

const itemRows = (item: StreamItem): readonly TimelineRow[] => item.kind === 'row' ? [item.row] : item.rows

/** The lines of each stretch by itself. A group gathers its records from a
 *  whole day, webhooks above all, and stands where its newest one does. Each
 *  stretch has to hold, and count, its own. */
export function stretchItems(rows: readonly TimelineRow[], minutes: WindowMinutes, groupReceipts: boolean, runs: Map<string, string>) {
  const stretches: { start: number | null; rows: TimelineRow[] }[] = []
  for (const row of rows) {
    const { start } = coordinate(row.instant, minutes * 60)
    const last = stretches.at(-1)
    if (last && last.start === start) last.rows.push(row)
    else stretches.push({ start, rows: [row] })
  }
  return stretches.flatMap(({ start, rows: own }) => streamItems(own, groupReceipts, runs).map<StreamItem>(item => {
    // A run of messages or approvals is named after its newest record, which
    // stands in one stretch. The other names cover a whole turn or day.
    if (item.kind === 'row' || (item.kind === 'chat' && item.scope === 'conversation')) return item
    return { ...item, id: item.kind === 'approvals' ? 'approvals:' + item.rows[0].id : `${item.id}@${start}` }
  }))
}

/** Fold the lines that stand in the same stretch of the clock. A stretch of
 *  which only the number of receipts is known has a line too. A line without a
 *  recorded time stays as it is. */
export function timelineLines(items: readonly StreamItem[], minutes: WindowMinutes | undefined,
  isOpen: (span: TimeWindow) => boolean, unread: readonly ReceiptCount[] = [], oldest = false): TimelineLine[] {
  const plain = (item: StreamItem, nested = false): TimelineLine => ({ item, nested, open: false })
  if (minutes === undefined) return items.map(item => plain(item))
  const stretches = new Map<number, { wall: number; items: StreamItem[]; unread: ReceiptCount[] }>()
  const stretchOf = (instant: Date | null) => {
    const { start, wall } = coordinate(instant, minutes * 60)
    if (start === null || wall === null) return null
    const found = stretches.get(start) ?? { wall, items: [], unread: [] }
    stretches.set(start, found)
    return found
  }
  const untimed: StreamItem[] = []
  for (const item of items) (stretchOf(leadingRow(item).instant)?.items ?? untimed).push(item)
  for (const count of unread) stretchOf(new Date(count.at * 1000))?.unread.push(count)
  const ordered = [...stretches].sort(([a], [b]) => oldest ? a - b : b - a)
  return [...ordered.flatMap<TimelineLine>(([start, { wall, items: members, unread: counts }]) => {
    const instant = new Date(start)
    const span: TimeWindow = {
      kind: 'window', id: `window:${minutes}:${start}`, from: start / 1000, until: start / 1000 + minutes * 60,
      range: [wall, wall + minutes * 60_000].map(ms => minuteFormat.format(ms)).join('–'),
      instant, day: calendarDay(instant), items: members, rows: members.flatMap(itemRows), unread: counts,
    }
    const open = isOpen(span)
    return [{ item: span, nested: false, open }, ...(open ? members.map(item => plain(item, true)) : [])]
  }), ...untimed.map(item => plain(item))]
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

const one = (row: TimelineRow): Tallied => ({
  keeper: rowKeeper(row), connection: row.connection, operation: operationOf(row), outcome: row.outcome, count: 1,
})

// A cable keeps only its last signal and a service's notice is seen only while
// this screen is open. Counted beside records that are kept, they would say
// that less happened earlier.
export const isKept = (row: TimelineRow) => row.flow !== 'patch' && row.flow !== 'change'

const tallied = ({ rows, unread }: TimeWindow): readonly Tallied[] => [...rows.filter(isKept).map(one), ...unread]

const total = (records: readonly Tallied[]) => records.reduce((sum, { count }) => sum + count, 0)

function tally(records: readonly Tallied[], operation: (record: Tallied) => string): Operation[] {
  const byKey = new Map<string, Operation>()
  for (const record of records) {
    const { providerId, providerLabel } = record.connection
    const name = operation(record)
    const key = JSON.stringify([providerId, name])
    byKey.set(key, { key, providerId, service: providerLabel, operation: name, count: (byKey.get(key)?.count ?? 0) + record.count })
  }
  return [...byKey.values()]
}

const byOperation = (records: readonly Tallied[]) => tally(records, record => record.operation)
export const operations = (rows: readonly TimelineRow[]) => byOperation(rows.map(one))

const mostFirst = (a: Operation, b: Operation) => b.count - a.count

// What one Keeper did, together by the service it went through.
function byService(records: readonly Tallied[]) {
  const services = new Map<string, Operation[]>()
  for (const operation of byOperation(records).sort(mostFirst)) {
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
  const services = tally(lines.flatMap(({ item }) => item.kind === 'window' ? tallied(item) : []), () => '').sort(mostFirst)
  return { services: services.slice(0, shownServices), others: services.length > shownServices }
}

export interface Count {
  readonly count: number
  /** Records that are not read yet may belong here too. */
  readonly partial: boolean
}

/** What a window holds: the records of each column, and what each Keeper did.
 *  The Keeper of the newest record comes first. */
export function windowSummary(span: TimeWindow, { services }: WindowColumns, gaps: readonly Gap[]) {
  const records = tallied(span)
  const keepers = new Map<string | null, Tallied[]>()
  for (const record of records) {
    const own = keepers.get(record.keeper)
    if (own) own.push(record)
    else keepers.set(record.keeper, [record])
  }
  const missing = gaps.filter(gap => gap.until > span.from && (gap.from ?? -Infinity) < span.until)
  const all = total(records)
  const shown = new Set(services.map(({ providerId }) => providerId))
  const counts = services.map<Count>(({ providerId }) => ({
    count: total(records.filter(record => record.connection.providerId === providerId)),
    partial: missing.some(gap => !gap.services || gap.services.has(providerId)),
  }))
  return {
    counts,
    others: { count: counts.reduce((left, { count }) => left - count, all),
      partial: missing.some(gap => !gap.services || Array.from(gap.services).some(id => !shown.has(id))) } satisfies Count,
    total: { count: all, partial: missing.length > 0 } satisfies Count,
    missing: new Set(missing.map(gap => gap.kind)),
    signals: span.rows.length - span.rows.filter(isKept).length,
    keepers: Array.from(keepers, ([keeper, own]) => ({ keeper, did: byService(own) })),
    failed: total(records.filter(record => record.outcome === 'failed')),
    waiting: total(records.filter(record => record.outcome === 'waiting')),
  }
}
