import type { DayCounts } from '../scene'

/** Two half hours at a time. An hour is unknown only when both halves are. */
export const byHour = (day: DayCounts): DayCounts => day.flatMap((n, i) => {
  const next = day[i + 1] ?? null
  return i % 2 === 1 ? [] : [n === null && next === null ? null : (n ?? 0) + (next ?? 0)]
})
