import { describe, expect, it } from 'vitest'
import {
  addToTimeline,
  EMPTY_TIMELINE,
  heldCount,
  heldEntries,
  TIMELINE_KIND_LIMIT,
  viewCount,
  viewEntries,
} from './logs-timeline'
import type { TimelineEntry } from './types'

function logLine(seq: number, tsUnix: number): TimelineEntry {
  return {
    id: `log:${seq}`,
    kind: 'LOG',
    seq,
    tsUnix,
    level: 'INFO',
    source: 'structured',
    module: 'keeper_runtime',
    keeper: null,
    message: `log ${seq}`,
    details: {},
  }
}

function event(n: number, tsUnix: number): TimelineEntry {
  return {
    id: `evt:${n}`,
    kind: 'EVT',
    seq: null,
    tsUnix,
    level: 'INFO',
    source: 'observer_sse',
    module: 'task_update',
    keeper: null,
    message: `event ${n}`,
    details: {},
  }
}

const ids = (entries: readonly TimelineEntry[]) => entries.map((entry) => entry.id)

describe('addToTimeline', () => {
  it('keeps every log line when a burst of newer events arrives', () => {
    const logs = Array.from({ length: 300 }, (_, i) => logLine(i, 1_000 + i))
    const burst = Array.from({ length: TIMELINE_KIND_LIMIT + 500 }, (_, i) => event(i, 5_000 + i))

    const held = addToTimeline(addToTimeline(EMPTY_TIMELINE, logs, false), burst, false)

    expect(held.logs).toHaveLength(300)
    expect(held.events).toHaveLength(TIMELINE_KIND_LIMIT)
    expect(held.events[0]?.id).toBe(`evt:${TIMELINE_KIND_LIMIT + 499}`)
    expect(held.events.at(-1)?.id).toBe('evt:500')
  })

  it('keeps the newest log lines of each kind up to the limit', () => {
    const logs = Array.from({ length: TIMELINE_KIND_LIMIT + 1 }, (_, i) => logLine(i, 1_000 + i))

    const held = addToTimeline(EMPTY_TIMELINE, logs, false)

    expect(held.logs).toHaveLength(TIMELINE_KIND_LIMIT)
    expect(held.logs.at(-1)?.id).toBe('log:1')
  })

  it('replaces the log lines on a reset and keeps the events', () => {
    const before = addToTimeline(EMPTY_TIMELINE, [logLine(1, 10), event(1, 11)], false)

    const after = addToTimeline(before, [logLine(2, 12)], true)

    expect(ids(after.logs)).toEqual(['log:2'])
    expect(ids(after.events)).toEqual(['evt:1'])
  })

  it('clears the log lines on a reset that carries none', () => {
    const before = addToTimeline(EMPTY_TIMELINE, [logLine(1, 10), event(1, 11)], false)

    const after = addToTimeline(before, [], true)

    expect(after.logs).toEqual([])
    expect(ids(after.events)).toEqual(['evt:1'])
  })

  it('holds one entry per id and breaks a time tie by sequence', () => {
    const held = addToTimeline(EMPTY_TIMELINE, [logLine(1, 10), logLine(2, 10), logLine(1, 10)], false)

    expect(ids(held.logs)).toEqual(['log:2', 'log:1'])
    expect(ids(addToTimeline(held, [logLine(2, 10)], false).logs)).toEqual(['log:2', 'log:1'])
  })
})

describe('viewEntries', () => {
  const held = addToTimeline(EMPTY_TIMELINE, [logLine(1, 10), event(1, 11), logLine(2, 12)], false)

  it('shows log lines alone, events alone, or both newest first', () => {
    expect(ids(viewEntries(held, 'LOGS'))).toEqual(['log:2', 'log:1'])
    expect(ids(viewEntries(held, 'EVENTS'))).toEqual(['evt:1'])
    expect(ids(viewEntries(held, 'ALL'))).toEqual(['log:2', 'evt:1', 'log:1'])
  })

  it('counts and hands over every held entry', () => {
    expect(heldCount(held)).toBe(3)
    expect([viewCount(held, 'LOGS'), viewCount(held, 'EVENTS'), viewCount(held, 'ALL')]).toEqual([2, 1, 3])
    expect(ids(addToTimeline(EMPTY_TIMELINE, heldEntries(held), false).logs)).toEqual(['log:2', 'log:1'])
  })
})
