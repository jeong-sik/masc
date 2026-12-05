/**
 * The Logs timeline holds log lines and Observer events in two buffers.
 *
 * One shared buffer let a burst of events push the log lines out: every
 * entry competed for the same 1,000 places. Each kind now keeps its own
 * newest 1,000, so an event burst fills only the event buffer.
 */

import type { TimelineEntry } from './types'

/** The newest entries each kind keeps. */
export const TIMELINE_KIND_LIMIT = 1000

export type LogEntry = TimelineEntry & { readonly kind: 'LOG' }
export type EventEntry = TimelineEntry & { readonly kind: 'EVT' }

/** An entry numbered in the order the timeline received it. An event's time
 *  is when it arrived, to the millisecond, and one burst delivers hundreds of
 *  events in the same millisecond: the number keeps them in arrival order. */
export type Received<E extends TimelineEntry> = E & { readonly arrival: number }

export interface TimelineBuffers {
  /** Log lines from the log read and its stream, newest first. */
  readonly logs: readonly Received<LogEntry>[]
  /** Observer events, newest first. */
  readonly events: readonly Received<EventEntry>[]
  /** How many entries these buffers have numbered; the next one gets this number. */
  readonly received: number
}

export const EMPTY_TIMELINE: TimelineBuffers = { logs: [], events: [], received: 0 }

/** What the timeline shows. It opens on log lines; events show when chosen. */
export type TimelineView = 'LOGS' | 'EVENTS' | 'ALL'

export const TIMELINE_VIEWS: readonly TimelineView[] = ['LOGS', 'EVENTS', 'ALL']

/** Newer time first; on the same time the later sequence, then the later arrival. */
function newestFirst(a: Received<TimelineEntry>, b: Received<TimelineEntry>): number {
  return b.tsUnix - a.tsUnix || (b.seq ?? 0) - (a.seq ?? 0) || b.arrival - a.arrival
}

function addToKind<E extends TimelineEntry>(
  held: readonly Received<E>[],
  incoming: readonly Received<E>[],
): readonly Received<E>[] {
  if (incoming.length === 0) return held
  const seen = new Set(held.map((entry) => entry.id))
  const next = [...held]
  for (const entry of incoming) {
    if (seen.has(entry.id)) continue
    seen.add(entry.id)
    next.push(entry)
  }
  next.sort(newestFirst)
  return next.slice(0, TIMELINE_KIND_LIMIT)
}

/** Adds a batch, in the order it arrived, to the buffers. A reset means the
 *  server sent a fresh snapshot of log lines, so it replaces the held log
 *  lines; no reset covers events, and they stay. */
export function addToTimeline(
  held: TimelineBuffers,
  incoming: readonly TimelineEntry[],
  resetLogs: boolean,
): TimelineBuffers {
  const logs: Received<LogEntry>[] = []
  const events: Received<EventEntry>[] = []
  let received = held.received
  for (const entry of incoming) {
    const arrival = received
    received += 1
    // `kind` is restated from the narrowed switch, so each buffer's type
    // holds only its own kind.
    switch (entry.kind) {
      case 'LOG':
        logs.push({ ...entry, kind: entry.kind, arrival })
        break
      case 'EVT':
        events.push({ ...entry, kind: entry.kind, arrival })
        break
      default: {
        // Fails to compile when TimelineKind gains a kind no buffer holds.
        const unheld: never = entry.kind
        void unheld
      }
    }
  }
  return {
    logs: addToKind(resetLogs ? [] : held.logs, logs),
    events: addToKind(held.events, events),
    received,
  }
}

/** Every held entry in the order it arrived, to hand a paused batch to the
 *  visible buffers, which number it again in that order. */
export function heldEntries(buffers: TimelineBuffers): readonly TimelineEntry[] {
  return [...buffers.logs, ...buffers.events].sort((a, b) => a.arrival - b.arrival)
}

export function heldCount(buffers: TimelineBuffers): number {
  return buffers.logs.length + buffers.events.length
}

/** The time from which ALL holds both kinds whole. A full buffer has dropped
 *  everything older than its oldest entry, so below that time ALL would show
 *  only the other kind, as if the first had nothing there. Null while
 *  neither buffer is full. */
function allViewFloor(buffers: TimelineBuffers): number | null {
  let floor: number | null = null
  for (const kind of [buffers.logs, buffers.events]) {
    const oldest = kind.length >= TIMELINE_KIND_LIMIT ? kind.at(-1) : undefined
    if (oldest === undefined) continue
    floor = floor === null ? oldest.tsUnix : Math.max(floor, oldest.tsUnix)
  }
  return floor
}

function allEntries(buffers: TimelineBuffers): Received<TimelineEntry>[] {
  const both: Received<TimelineEntry>[] = [...buffers.logs, ...buffers.events]
  const floor = allViewFloor(buffers)
  return floor === null ? both : both.filter((entry) => entry.tsUnix >= floor)
}

/** Where ALL starts when it leaves held entries out, and how many it leaves
 *  out; they stay in LOGS and EVENTS. Null when ALL shows every held entry. */
export interface AllViewCut {
  readonly floor: number
  readonly hidden: number
}

export function allViewCut(buffers: TimelineBuffers): AllViewCut | null {
  const floor = allViewFloor(buffers)
  if (floor === null) return null
  const hidden = heldCount(buffers) - allEntries(buffers).length
  return hidden > 0 ? { floor, hidden } : null
}

/** How many entries a view shows. */
export function viewCount(buffers: TimelineBuffers, view: TimelineView): number {
  switch (view) {
    case 'LOGS':
      return buffers.logs.length
    case 'EVENTS':
      return buffers.events.length
    case 'ALL':
      return allEntries(buffers).length
  }
}

/** The entries a view shows, newest first. */
export function viewEntries(buffers: TimelineBuffers, view: TimelineView): readonly TimelineEntry[] {
  switch (view) {
    case 'LOGS':
      return buffers.logs
    case 'EVENTS':
      return buffers.events
    case 'ALL':
      return allEntries(buffers).sort(newestFirst)
  }
}
