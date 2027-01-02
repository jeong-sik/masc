import { describe, expect, it, vi } from 'vitest'
import { connectorCalls, type TimelineSource } from './connector-timeline-model'
import type { KeeperCalls } from './connector-timeline-read'
import { earlierCalls, type EarlierCalls } from './connector-earlier-calls'
import type { KeeperToolCallEntry } from './types'

const source = (name: string): TimelineSource => ({ name, ownership: { kind: 'operator' },
  connections: [{ providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }] })
const calls = (owner: TimelineSource, ...times: number[]) => connectorCalls(owner, times.map((ts): KeeperToolCallEntry => ({
  ts, keeper: owner.name, tool: 'github_get_pr_info', record_kind: 'tool_call', duration_ms: 1, outcome: 'succeeded',
  execution_id: `${owner.name}-${ts}`, input: null, output: null, turn_ref: 'trace#1' })))
const all = () => true

/** A log that answers at most `limit` calls of a period, the newest ones. */
function log(times: readonly number[], limit: number) {
  const asked: [number, number][] = []
  const read = vi.fn(async (owner: TimelineSource, from: number, until: number): Promise<KeeperCalls> => {
    asked.push([from, until])
    const found = times.filter(ts => ts >= from && ts < until)
    const kept = found.slice(0, limit)
    return { name: owner.name, rows: calls(owner, ...kept), full: found.length > limit, from: kept.at(-1) }
  })
  return { asked, read }
}

describe('Connector calls behind the newest page', () => {
  const studio = source('studio')
  const page = (...times: number[]): KeeperCalls => ({ name: 'studio', rows: calls(studio, ...times), full: true, from: times.at(-1) })

  it('reads back to the moment the list shows, keeps each call once, and goes on only when asked further', async () => {
    const { read, asked } = log([100, 95, 90, 85, 80, 75, 70, 60, 50], 3)
    const seen: EarlierCalls[] = []
    const reader = earlierCalls(new AbortController().signal, [studio], new Map([['studio', page(100, 95)]]), read, next => seen.push(next))
    reader.want(72, all)
    await vi.waitFor(() => expect(seen.at(-1)?.from).toBe(72))
    // 95 also stands at the end of the newest page.
    expect(seen.at(-1)!.rows.map(row => row.entry.ts)).toEqual([90, 85, 80, 75])
    const before = asked.length
    reader.want(80, all)
    await Promise.resolve()
    expect(asked).toHaveLength(before)
    reader.want(55, all)
    await vi.waitFor(() => expect(seen.at(-1)?.from).toBe(55))
    expect(seen.at(-1)!.rows.map(row => row.entry.ts)).toEqual([90, 85, 80, 75, 70, 60])
  })

  it('starts at the end of a list of past days, not at the newest page', async () => {
    const { read, asked } = log([95, 90, 45, 40, 30], 3)
    const seen: EarlierCalls[] = []
    earlierCalls(new AbortController().signal, [studio], new Map([['studio', page(100)]]), read, next => seen.push(next), 50).want(20, all)
    await vi.waitFor(() => expect(seen.at(-1)?.from).toBe(20))
    expect(seen.at(-1)!.rows.map(row => row.entry.ts)).toEqual([45, 40, 30])
    expect(Math.max(...asked.map(([, until]) => until))).toBeCloseTo(50, 1)
  })

  it('reads only the chosen Keepers whose newest page left calls out', async () => {
    const voice = source('voice')
    const art = source('art')
    const { read } = log([], 3)
    const reader = earlierCalls(new AbortController().signal, [studio, voice, art], new Map<string, KeeperCalls>([
      ['studio', page(100)], ['voice', { name: 'voice', rows: [], full: false }], ['art', { ...page(100), name: 'art' }],
    ]), read, () => {})
    reader.want(10, owner => owner.name !== 'art')
    await vi.waitFor(() => expect(read).toHaveBeenCalled())
    expect(read.mock.calls.map(([owner]) => owner.name)).toEqual(['studio'])
  })

  it('reaches no further back than the log does, and remembers where calls were lost', async () => {
    const seen: EarlierCalls[] = []
    const begun = vi.fn(async (): Promise<KeeperCalls> => ({ name: 'studio', rows: calls(studio, 60), full: false, from: 60, keptFrom: 50 }))
    const reader = earlierCalls(new AbortController().signal, [studio], new Map([['studio', page(100)]]), begun, next => seen.push(next))
    reader.want(10, all)
    await vi.waitFor(() => expect(seen).toHaveLength(1))
    expect(seen[0]).toMatchObject({ from: 50, keptFrom: 50, failed: false })
    reader.want(5, all)
    await Promise.resolve()
    expect(begun).toHaveBeenCalledTimes(1)

    const holed: EarlierCalls[] = []
    const losing = vi.fn(async (_: TimelineSource, from: number): Promise<KeeperCalls> =>
      ({ name: 'studio', rows: calls(studio, from + 1), full: false, from: from + 1, lost: from === 50 }))
    const onward = earlierCalls(new AbortController().signal, [studio], new Map([['studio', page(100)]]), losing, next => holed.push(next))
    onward.want(50, all)
    await vi.waitFor(() => expect(holed).toHaveLength(1))
    expect(holed[0]).toMatchObject({ from: 50, lostUntil: 100, failed: false })
    onward.want(10, all)
    await vi.waitFor(() => expect(holed).toHaveLength(2))
    expect(holed[1]).toMatchObject({ from: 10, lostUntil: 100 })
    expect(holed[1]!.rows.map(row => row.entry.ts)).toEqual([51, 11])
  })

  it('keeps what it has and stops when a read fails or gets no further', async () => {
    const broken: EarlierCalls[] = []
    const failing = vi.fn(async (): Promise<KeeperCalls> => ({ name: 'studio', rows: [], failed: true }))
    earlierCalls(new AbortController().signal, [studio], new Map([['studio', page(100)]]), failing, next => broken.push(next)).want(10, all)
    await vi.waitFor(() => expect(broken).toHaveLength(1))
    expect(broken[0]).toMatchObject({ from: 100, failed: true })

    // More calls in one instant than an answer holds.
    const stuck: EarlierCalls[] = []
    const same = vi.fn(async (): Promise<KeeperCalls> => ({ ...page(100), full: true }))
    earlierCalls(new AbortController().signal, [studio], new Map([['studio', page(100)]]), same, next => stuck.push(next)).want(10, all)
    await vi.waitFor(() => expect(stuck).toHaveLength(1))
    await Promise.resolve()
    expect(same).toHaveBeenCalledTimes(1)
  })
})
