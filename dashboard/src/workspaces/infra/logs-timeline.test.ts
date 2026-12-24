import { describe, expect, it } from 'vitest'
import {
  addToTimeline,
  allViewCut,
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
    turnId: null,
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
    turnId: null,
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

  // Observer events carry their arrival time to the millisecond, and one
  // burst lands hundreds of them in the same millisecond.
  it('puts the event that arrived last first when events share a millisecond', () => {
    const first = addToTimeline(EMPTY_TIMELINE, [event(0, 7), event(1, 7), event(2, 7)], false)

    const held = addToTimeline(first, [event(3, 8), event(4, 8), event(5, 8)], false)

    expect(ids(held.events)).toEqual(['evt:5', 'evt:4', 'evt:3', 'evt:2', 'evt:1', 'evt:0'])
  })

  it('keeps the newest events of a same-millisecond burst over the limit', () => {
    const burst = Array.from({ length: TIMELINE_KIND_LIMIT + 200 }, (_, i) => event(i, 9))

    const held = addToTimeline(EMPTY_TIMELINE, burst, false)

    expect(held.events).toHaveLength(TIMELINE_KIND_LIMIT)
    expect(held.events[0]?.id).toBe(`evt:${TIMELINE_KIND_LIMIT + 199}`)
    expect(held.events.at(-1)?.id).toBe('evt:200')
  })

  it('hands a paused batch over after what was shown, in the order it arrived', () => {
    const shown = addToTimeline(EMPTY_TIMELINE, [event(0, 7)], false)
    const paused = addToTimeline(EMPTY_TIMELINE, [event(1, 7), logLine(1, 6), event(2, 7)], false)

    const resumed = addToTimeline(shown, heldEntries(paused), false)

    expect(ids(heldEntries(paused))).toEqual(['evt:1', 'log:1', 'evt:2'])
    expect(ids(resumed.events)).toEqual(['evt:2', 'evt:1', 'evt:0'])
    expect(ids(resumed.logs)).toEqual(['log:1'])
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
    const handed = addToTimeline(EMPTY_TIMELINE, heldEntries(held), false)
    expect(ids(handed.logs)).toEqual(['log:2', 'log:1'])
    expect(ids(handed.events)).toEqual(['evt:1'])
  })
})

describe('allViewCut', () => {
  it('starts ALL where a full buffer stops holding its kind, and counts what it leaves out', () => {
    const logs = [logLine(1, 100), logLine(2, 4_000), logLine(3, 6_000)]
    const events = Array.from({ length: TIMELINE_KIND_LIMIT }, (_, i) => event(i, 5_000 + i))
    const held = addToTimeline(EMPTY_TIMELINE, [...logs, ...events], false)

    // The oldest held event is at 5,000; below it events were dropped, so
    // the two log lines there stay in LOGS only.
    expect(allViewCut(held)).toEqual({ floor: 5_000, hidden: 2 })
    const all = viewEntries(held, 'ALL')
    expect(all).toHaveLength(TIMELINE_KIND_LIMIT + 1)
    expect(viewCount(held, 'ALL')).toBe(all.length)
    expect(ids(all)).toContain('log:3')
    expect(ids(all)).not.toContain('log:2')
    expect(ids(viewEntries(held, 'LOGS'))).toEqual(['log:3', 'log:2', 'log:1'])
  })

  it('leaves ALL whole while no buffer is full or nothing older is held', () => {
    expect(allViewCut(addToTimeline(EMPTY_TIMELINE, [logLine(1, 10), event(1, 11)], false))).toBeNull()

    const events = Array.from({ length: TIMELINE_KIND_LIMIT }, (_, i) => event(i, 5_000 + i))
    const held = addToTimeline(EMPTY_TIMELINE, [logLine(1, 9_000), ...events], false)
    expect(allViewCut(held)).toBeNull()
    expect(viewCount(held, 'ALL')).toBe(TIMELINE_KIND_LIMIT + 1)
  })
})
