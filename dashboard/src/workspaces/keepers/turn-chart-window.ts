import type { TurnRecordEntry } from '../../api/dashboard-turn-records'

/** A reset can restart turn numbers. Keep gaps in the same positions in both
 * charts and only adjust the plotted coordinate when two timestamps collide. */
export function turnChartWindow(records: readonly TurnRecordEntry[]) {
  let previous = -Infinity
  return records
    .filter(r => Number.isFinite(r.ts) && r.ts > 0)
    .sort((a, b) => a.ts - b.ts || a.absolute_turn - b.absolute_turn)
    .slice(-60)
    .map(record => {
      const x = record.ts <= previous ? previous + 0.001 : record.ts
      previous = x
      return { x, record }
    })
}
