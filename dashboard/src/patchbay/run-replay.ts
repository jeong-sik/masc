import type { PassageAttempt, PassageTurnHistory, WaitOverlap } from './cable-passages'
import type { Collaboration } from '../api/keeper-turn-collaboration'

// Intersect with the selected interval. Even if the clock moved back
// between two turns, no instant is counted twice in the summary.
export function waitBreakdown(start: number, end: number, items: readonly WaitOverlap[], ongoingStart?: number) {
  if (!Number.isFinite(start) || !Number.isFinite(end) || end < start) return null
  const rows = items.flatMap(({ activity, turn }) => {
    const from = Math.max(turn.start, start)
    const to = Math.min(turn.end, end)
    return to > from ? [{ from, to, activity, turn }] : []
  }).sort((a, b) => a.from - b.from)
  let edge = start
  let occupied = 0
  for (const { from, to } of rows) {
    occupied += Math.max(0, to - Math.max(from, edge))
    edge = Math.max(edge, to)
  }
  // The open suffix belongs to the observation, never to the closed
  // attempts. A live turn cannot precede the last recorded close.
  let ongoing = 0
  if (ongoingStart !== undefined) {
    if (!Number.isFinite(ongoingStart) || ongoingStart > end || (rows.length && ongoingStart < edge)) return null
    ongoing = end - Math.max(start, ongoingStart)
    occupied += ongoing
  }
  const total = end - start
  return { total, rows, ongoing, occupied: Math.min(total, occupied), other: Math.max(0, total - occupied) }
}

// The server can prove coverage even for an idle gap. A partial page
// without that evidence must contain an actual turn spanning delivery.
export function coversDelivery(history: PassageTurnHistory, delivered: number): boolean {
  if (!Number.isFinite(delivered) || history.boundary === 'READ_ERROR') return false
  if (history.waitCoverage !== undefined) return history.waitCoverage === 'REACHED_DELIVERY'
  if (history.boundary === 'LOG_START') return !history.before
  return history.overlaps?.some(({ turn }) => turn.start <= delivered && delivered < turn.end) ?? false
}

export type QueueReplay =
  | { readonly kind: 'unavailable'; readonly reason: 'missing' | 'retry' | 'clock' | 'ambiguous' }
  | { readonly kind: 'modeled'; readonly delivered: number; readonly observed: number
      readonly alternate: number; readonly elapsed: number; readonly locked: number; readonly other: number
      readonly moved: readonly PassageAttempt[]; readonly lastFinish: number }

// No live queue access. Conservatively move only a contiguous suffix of
// completed, schedule-only turns. Leave every other job and all unexplained
// waiting time ahead of the selected first attempt. Moving a later job ahead
// would otherwise also jump over non-scheduled work, or preempt a running job.
export function replayQueue(delivered: number, turn: PassageAttempt, history: PassageTurnHistory): QueueReplay {
  if (history.waitCoverage === 'CLOCK_CONFLICT') return { kind: 'unavailable', reason: 'clock' }
  if (!coversDelivery(history, delivered) || !history.overlaps) {
    return { kind: 'unavailable', reason: 'missing' }
  }
  const first = history.attempts[0]
  if (!first || first.ref !== turn.ref) return { kind: 'unavailable', reason: 'retry' }
  if (first.start !== turn.start || first.end !== turn.end || first.outcome !== turn.outcome) {
    return { kind: 'unavailable', reason: 'ambiguous' }
  }
  const wait = waitBreakdown(delivered, turn.start, history.overlaps)
  if (!wait || !Number.isFinite(turn.end) || turn.end < turn.start
    || history.overlaps.some(r => !Number.isFinite(r.turn.start) || !Number.isFinite(r.turn.end) || r.turn.end < r.turn.start)) {
    return { kind: 'unavailable', reason: 'clock' }
  }
  const seen = new Set(history.attempts.map(attempt => attempt.ref))
  let end = delivered
  let locked = 0
  const moved: PassageAttempt[] = []
  for (const row of wait.rows) {
    const job = row.turn
    if (seen.has(job.ref) || row.from < end || job.end > turn.start) {
      return { kind: 'unavailable', reason: 'ambiguous' }
    }
    end = row.to
    seen.add(job.ref)
    if (row.activity === 'SCHEDULED' && job.start > delivered && job.outcome === 'COMPLETED') {
      moved.push(job)
    } else {
      moved.length = 0
      locked = end - delivered
    }
  }
  const delay = moved.reduce((sum, row) => sum + (row.end - row.start), 0)
  const alternate = Math.max(locked, wait.total - delay)
  const elapsed = turn.end - turn.start
  return { kind: 'modeled', delivered, observed: wait.total, alternate, elapsed, locked, other: wait.other, moved,
    lastFinish: delivered + alternate + elapsed + delay }
}

export interface WorkerPlan {
  readonly count: number
  readonly keepers: number
  readonly serial: number
  readonly parallel: number
  readonly recorded: number
}

// Hypothetical single-server peers with simultaneous release, fixed durations
// and no dependencies. Never split a physical batch across hypothetical workers.
export function replayWorkers(data: Collaboration | null): WorkerPlan | null {
  if (!data || data.partial) return null
  const runs = new Map<string, { from: number; to: number }>()
  const loads = new Map<string, number>()
  let first = Infinity
  let last = -Infinity
  let serial = 0
  for (const row of data.branches) {
    if (row.relation !== 'DISPATCHED') continue
    const run = row.execution
    if (row.state !== 'SUCCEEDED' || !run || !Number.isFinite(run.openedAt) || !Number.isFinite(run.closedAt)
      || run.closedAt <= run.openedAt) return null
    const key = JSON.stringify([row.peer, run.turnRef])
    const prior = runs.get(key)
    if (prior) {
      if (prior.from !== run.openedAt || prior.to !== run.closedAt) return null
      continue
    }
    runs.set(key, { from: run.openedAt, to: run.closedAt })
    const duration = run.closedAt - run.openedAt
    loads.set(row.peer, (loads.get(row.peer) ?? 0) + duration)
    first = Math.min(first, run.openedAt)
    last = Math.max(last, run.closedAt)
    serial += duration
  }
  if (loads.size < 2) return null
  return { count: runs.size, keepers: loads.size, serial, parallel: Math.max(...loads.values()), recorded: last - first }
}
