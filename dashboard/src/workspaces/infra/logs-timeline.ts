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

export interface TimelineBuffers {
  /** Log lines from the log read and its stream, newest first. */
  readonly logs: readonly TimelineEntry[]
  /** Observer events, newest first. */
  readonly events: readonly TimelineEntry[]
}

export const EMPTY_TIMELINE: TimelineBuffers = { logs: [], events: [] }

/** What the timeline shows. It opens on log lines; events show when chosen. */
export type TimelineView = 'LOGS' | 'EVENTS' | 'ALL'

export const TIMELINE_VIEWS: readonly TimelineView[] = ['LOGS', 'EVENTS', 'ALL']

function newestFirst(a: TimelineEntry, b: TimelineEntry): number {
  return b.tsUnix - a.tsUnix || (b.seq ?? 0) - (a.seq ?? 0)
}

function addToKind(held: readonly TimelineEntry[], incoming: readonly TimelineEntry[]): readonly TimelineEntry[] {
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

/** Adds a batch to the buffers. A reset means the server sent a fresh
 *  snapshot of log lines, so it replaces the held log lines; no reset covers
 *  events, and they stay. */
export function addToTimeline(
  held: TimelineBuffers,
  incoming: readonly TimelineEntry[],
  resetLogs: boolean,
): TimelineBuffers {
  return {
    logs: addToKind(resetLogs ? [] : held.logs, incoming.filter((entry) => entry.kind === 'LOG')),
    events: addToKind(held.events, incoming.filter((entry) => entry.kind === 'EVT')),
  }
}

/** Every held entry, to hand a paused batch to the visible buffers. */
export function heldEntries(buffers: TimelineBuffers): readonly TimelineEntry[] {
  return [...buffers.logs, ...buffers.events]
}

export function heldCount(buffers: TimelineBuffers): number {
  return buffers.logs.length + buffers.events.length
}

/** How many entries a view holds, without ordering them. */
export function viewCount(buffers: TimelineBuffers, view: TimelineView): number {
  switch (view) {
    case 'LOGS':
      return buffers.logs.length
    case 'EVENTS':
      return buffers.events.length
    case 'ALL':
      return heldCount(buffers)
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
      return [...buffers.logs, ...buffers.events].sort(newestFirst)
  }
}
