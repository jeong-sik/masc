import { describe, expect, it, vi } from 'vitest'
import { ok } from '../../lib/result'
import type { TimelineSource } from './connector-timeline-model'
import type { KeeperToolCallsData, KeeperToolResultResponse } from './types'
import { readConnectorCalls, timelinePageReader } from './connector-timeline-read'

const sources: TimelineSource[] = ['art', 'audio', 'design', 'voice', 'studio', 'print'].map(name => ({
  name, ownership: { kind: 'operator' },
  connections: [{ providerId: 'slack', providerLabel: 'Slack', state: { kind: 'on' } }],
}))

function gate() {
  let resolve!: () => void
  const promise = new Promise<void>(done => { resolve = done })
  return { promise, resolve }
}

function calls(keeper: string): KeeperToolCallsData {
  return { keeper, entries: [], count: 0, health: 'ok', retained: null }
}

describe('Progressive connector reads', () => {
  it('publishes fast Keepers before a slow one and distinguishes unavailable or mismatched logs', async () => {
    const slow = gate()
    const done: string[] = []
    const loader = readConnectorCalls(sources, 50, new AbortController().signal, page =>
      done.push(page.name + (page.failed ? '!' : '')), async keeper => {
        if (keeper === 'art') await slow.promise
        if (keeper === 'voice') throw Error('no result')
        return ok(calls(keeper === 'studio' ? 'another' : keeper))
      })
    await vi.waitFor(() => expect(done).toContain('print'))
    expect(done).not.toContain('art')
    expect(done).toEqual(expect.arrayContaining(['voice!', 'studio!']))
    slow.resolve()
    await loader
    expect(done.at(-1)).toBe('art')
  })

  it('drops late results and stops scheduling unvisited Keepers after cancellation', async () => {
    const controller = new AbortController()
    const pending = gate()
    const publish = vi.fn()
    const read = vi.fn(async (keeper: string) => {
      await pending.promise
      return ok(calls(keeper))
    })
    const finished = readConnectorCalls(sources, 50, controller.signal, publish, read)
    expect(read.mock.calls.length).toBeGreaterThan(0)
    expect(read.mock.calls.length).toBeLessThan(sources.length)
    controller.abort()
    pending.resolve()
    await finished
    expect(publish).not.toHaveBeenCalled()
    expect(read.mock.calls.length).toBeLessThan(sources.length)
  })

  it('reuses completed originals within this view only and never conflates equal execution ids across Keepers', async () => {
    const read = vi.fn(async (_keeper: string, executionId: string) => ok<KeeperToolResultResponse>({
      state: 'page', executionId, content: 'x', totalBytes: 1, recordedBytes: 1,
      offset: 0, nextOffset: 1, eof: true, encoding: 'utf-8', isError: false,
    }))
    const page = timelinePageReader(read)
    const ctrl = new AbortController()
    await page('art', 'one', 16384, ctrl.signal)
    await page('art', 'one', 16384, ctrl.signal)
    await page('audio', 'one', 16384, ctrl.signal)
    expect(read).toHaveBeenCalledTimes(2)
    await timelinePageReader(read)('art', 'one', 16384, ctrl.signal)
    expect(read).toHaveBeenCalledTimes(3)
    ctrl.abort()
    expect((await page('art', 'one', 16384, ctrl.signal)).ok).toBe(false)
  })

  it('rejects an original for a different execution and does not remember a pending result', async () => {
    const read = vi.fn(async (_keeper: string, executionId: string) =>
      ok<KeeperToolResultResponse>({ state: 'pending', executionId: executionId === 'a' ? 'other' : executionId }))
    const fetch = timelinePageReader(read)
    const ctrl = new AbortController()
    expect((await fetch('art', 'a', 16384, ctrl.signal)).ok).toBe(false)
    for (const _ of [1, 2]) expect((await fetch('art', 'b', 16384, ctrl.signal)).ok).toBe(true)
    expect(read).toHaveBeenCalledTimes(3)
  })
})
