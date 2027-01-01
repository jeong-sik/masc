import { coordinate, minuteFormat } from './connector-timeline-columns'
import type { DecisionSource } from './connector-decision-model'
import { flows, outcomes } from './connector-timeline-labels'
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

const askers = { inputs: 'MCP 입력', approvals: '도구', gate: 'Gate' } satisfies Record<Exclude<DecisionSource, 'asks'>, string>

function deed(row: TimelineRow): string {
  switch (row.flow) {
    case 'in':
    case 'out': return row.connection.providerLabel + ' ' + flows[row.flow]
    case 'tool': return !row.summary && row.entry.turn_ref !== undefined ? '턴' : flows.tool
    case 'patch':
    case 'change': return flows[row.flow]
    case 'decision':
      if (row.source !== 'asks') return askers[row.source] + ' ' + outcomes[row.outcome]
      return row.outcome === 'withdrawn' ? outcomes.withdrawn : row.outcome === 'answered' ? '질문 답변' : '질문'
  }
}

/** Who did what in a window, the Keeper of its first line first. A turn counts
 *  once however many calls it made; a conversation counts its messages. */
export function windowSummary({ items, rows }: TimeWindow) {
  const keepers = new Map<string | null, Map<string, number>>()
  for (const item of items) {
    for (const row of item.kind === 'turn' ? [item.rows[0]] : itemRows(item)) {
      const keeper = rowKeeper(row)
      const deeds = keepers.get(keeper) ?? new Map<string, number>()
      const label = deed(row)
      deeds.set(label, (deeds.get(label) ?? 0) + 1)
      keepers.set(keeper, deeds)
    }
  }
  return {
    keepers: Array.from(keepers, ([keeper, deeds]) => ({ keeper, deeds: Array.from(deeds) })),
    failed: rows.filter(row => row.outcome === 'failed').length,
    waiting: rows.filter(row => row.outcome === 'waiting').length,
  }
}
