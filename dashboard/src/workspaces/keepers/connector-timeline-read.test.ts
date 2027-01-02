import { afterEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { toolCallsRead, toolCallsReply, type StubCalls } from '../../test-support/tool-calls-graphql'
import { fetchKeeperToolResultApi } from './keeper-tool-result-read'
import { readKeeperToolCalls } from './keeper-tool-calls-read'
import { applyToolResultPage } from './tool-result-state'
import { ok } from '../../lib/result'
import { connectorCalls, type TimelineFilters, type TimelineSource } from './connector-timeline-model'
import type { KeeperToolCallsData, KeeperToolResultResponse } from './types'
import type { TimelinePeriod } from './connector-call-window'
import { readConnectorCalls, timelinePageReader, type KeeperCalls } from './connector-timeline-read'
import { readPersonalCalls } from './connector-personal'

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
  return { keeper, entries: [], count: 0, health: 'ok', stale_reason: null }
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

  it('warns only when rows are missing, not when a Keeper has been idle', async () => {
    const health: Record<string, string> = { art: 'stale', audio: 'coverage_gap', design: 'ok' }
    const pages: Record<string, { failed: boolean, warning: string | undefined }> = {}
    await readConnectorCalls(sources.slice(0, 3), 50, new AbortController().signal,
      page => { pages[page.name] = { failed: page.failed === true, warning: page.warning } },
      async keeper => ok({ ...calls(keeper), health: health[keeper] ?? 'ok' }))
    expect(pages).toStrictEqual({
      art: { failed: false, warning: undefined },
      audio: { failed: false, warning: '기록 공백' },
      design: { failed: false, warning: undefined },
    })
  })

  it('says there may be older calls when a full page left out one it could not read', async () => {
    const full: Record<string, boolean | undefined> = {}
    await readConnectorCalls(sources.slice(0, 2), 50, new AbortController().signal,
      page => { full[page.name] = page.full },
      async keeper => ok({ ...calls(keeper), count: keeper === 'art' ? 50 : 49 }))
    expect(full).toEqual({ art: true, audio: false })
  })

  it('moves a newly selected Keeper to the next free slot and still reads the roster once', async () => {
    const selected: { current: TimelineFilters } = { current: {} }
    const visits: string[] = []
    const paused = gate()
    const next = gate()
    const posted: string[] = []
    const done = readConnectorCalls(sources, 50, new AbortController().signal, page => posted.push(page.name),
      async keeper => {
        visits.push(keeper)
        if (keeper === 'art') await next.promise
        else if (keeper !== 'print') await paused.promise
        return ok(calls(keeper))
      }, () => selected.current)
    expect(visits).not.toContain('print')
    const started = visits.length
    selected.current = { keepers: ['print'] }
    next.resolve()
    await vi.waitFor(() => expect(visits.length).toBeGreaterThan(started))
    expect(visits[started]).toBe('print')
    expect(posted).toContain('print')
    paused.resolve()
    await done
    expect(visits.sort()).toEqual(sources.map(s => s.name).sort())
  })

  it('uses both Keeper and service on refresh, and respects a change of selection mid-read', async () => {
    const roster = sources.map(s => s.name === 'art' || s.name === 'print'
      ? { ...s, connections: [{ ...s.connections[0]!, providerId: 'github' }] } : s)
    let selection: TimelineFilters = { keepers: ['audio', 'print'], services: ['github'] }
    const visits: string[] = []
    const pending = gate()
    const done = readConnectorCalls(roster, 50, new AbortController().signal, () => {}, async keeper => {
      visits.push(keeper)
      await pending.promise
      return ok(calls(keeper))
    }, () => selection)
    expect(visits[0]).toBe('print')
    const started = visits.length
    selection = { keepers: ['unlisted', 'studio'] }
    pending.resolve()
    await done
    expect(visits[started]).toBe('studio')
    expect(visits.sort()).toEqual(sources.map(s => s.name).sort())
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
    const ctrl = new AbortController()
    const page = timelinePageReader(ctrl.signal, read).read
    await page('art', 'one', 16384, ctrl.signal)
    await page('art', 'one', 16384, ctrl.signal)
    await page('audio', 'one', 16384, ctrl.signal)
    expect(read).toHaveBeenCalledTimes(2)
    await timelinePageReader(ctrl.signal, read).read('art', 'one', 16384, ctrl.signal)
    expect(read).toHaveBeenCalledTimes(3)
    ctrl.abort()
    expect((await page('art', 'one', 16384, ctrl.signal)).ok).toBe(false)
  })

  it('shares the artifact read under the same cache and limit, apart from the recorded first page', async () => {
    const read = vi.fn(async (
      _keeper: string, executionId: string, _bytes?: number, _signal?: AbortSignal, _opts?: { readonly original?: 'artifact' },
    ) => ok<KeeperToolResultResponse>({
      state: 'page', executionId, content: 'x', totalBytes: 1, recordedBytes: 1,
      offset: 0, nextOffset: 1, eof: true, encoding: 'utf-8', isError: false,
    }))
    const ctrl = new AbortController()
    const page = timelinePageReader(ctrl.signal, read).read
    await page('art', 'one', 16384, ctrl.signal, { original: 'artifact' })
    await page('art', 'one', 16384, ctrl.signal, { original: 'artifact' })
    expect(read).toHaveBeenCalledTimes(1)
    expect(read.mock.calls[0]?.[4]).toEqual({ original: 'artifact' })
    await page('art', 'one', 16384, ctrl.signal)
    expect(read).toHaveBeenCalledTimes(2)
  })

  it('rejects an original for a different execution and does not remember a pending result', async () => {
    const read = vi.fn(async (_keeper: string, executionId: string) =>
      ok<KeeperToolResultResponse>({ state: 'pending', executionId: executionId === 'a' ? 'other' : executionId }))
    const ctrl = new AbortController()
    const fetch = timelinePageReader(ctrl.signal, read).read
    expect((await fetch('art', 'a', 16384, ctrl.signal)).ok).toBe(false)
    for (const _ of [1, 2]) expect((await fetch('art', 'b', 16384, ctrl.signal)).ok).toBe(true)
    expect(read).toHaveBeenCalledTimes(3)
  })

  it('shares a running original across row replacement without passing a result to the departed row', async () => {
    const slow = gate()
    const scope = new AbortController()
    const first = new AbortController()
    const second = new AbortController()
    const read = vi.fn(async (_keeper: string, executionId: string, _size?: number, signal?: AbortSignal) => {
      await slow.promise
      expect(signal?.aborted).toBe(false)
      return ok<KeeperToolResultResponse>({ state: 'page', executionId, content: 'x', totalBytes: 1, recordedBytes: 1,
        offset: 0, nextOffset: 1, eof: true, encoding: 'utf-8', isError: false })
    })
    const page = timelinePageReader(scope.signal, read).read
    const orphan = page('art', 'one', 16384, first.signal)
    first.abort()
    const replacement = page('art', 'one', 16384, second.signal)
    slow.resolve()
    expect(await orphan).toMatchObject({ ok: false, error: { kind: 'aborted' } })
    expect(await replacement).toMatchObject({ ok: true, value: { content: 'x' } })
    expect(read).toHaveBeenCalledTimes(1)
    scope.abort()
    expect((await page('art', 'one', 16384, second.signal)).ok).toBe(false)
  })

  it('prioritizes a selection without a stale result evicting its replacement', async () => {
    const scope = new AbortController()
    const slow = gate()
    const signals: AbortSignal[] = []
    const reader = timelinePageReader(scope.signal, async (_name, executionId, _bytes, signal) => {
      signals.push(signal!)
      if (signals.length === 1) await slow.promise
      return ok<KeeperToolResultResponse>({ state: 'page', executionId, content: 'x', totalBytes: 1, recordedBytes: 1,
        offset: 0, nextOffset: 1, eof: true, encoding: 'utf-8', isError: false })
    })
    const wanted = connectorCalls(sources[1]!, [{
      ts: 1, keeper: 'audio', tool: 'slack_search_messages', record_kind: 'tool_call',
      outcome: 'succeeded', execution_id: 'same', input: null, output: null, duration_ms: 2,
    }])
    const old = reader.read('art', 'same', 16384, scope.signal)
    const audio = reader.read('audio', 'same', 16384, scope.signal)
    reader.focus(wanted)
    expect(signals[0]?.aborted).toBe(true)
    expect(signals[1]?.aborted).toBe(false)
    expect((await audio).ok).toBe(true)
    expect((await reader.read('art', 'same', 16384, scope.signal)).ok).toBe(true)
    slow.resolve()
    expect(await old).toMatchObject({ ok: false, error: { kind: 'aborted' } })
    expect((await reader.read('art', 'same', 16384, scope.signal)).ok).toBe(true)
    expect(signals).toHaveLength(3)
  })

  it('does not start discarded queue entries and aborts running originals when the timeline closes', async () => {
    const scope = new AbortController()
    const rows = sources.map(() => new AbortController())
    const slow = gate()
    const started: AbortSignal[] = []
    const page = timelinePageReader(scope.signal, async (_keeper, executionId, _size, signal) => {
      started.push(signal!)
      await slow.promise
      return ok({ state: 'pending', executionId })
    }).read
    const requests = rows.map((row, i) => page('art', String(i), 16384, row.signal))
    const active = started.length
    expect(active).toBeGreaterThan(0)
    expect(active).toBeLessThan(requests.length)
    rows.forEach(row => row.abort())
    expect(started.every(signal => !signal.aborted)).toBe(true)
    scope.abort()
    expect(started.every(signal => signal.aborted)).toBe(true)
    slow.resolve()
    expect((await Promise.all(requests)).every(r => !r.ok)).toBe(true)
    expect(started).toHaveLength(active)
  })
})

describe('Personal connector reads', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })
  it.each([
    ['stale', undefined],
    ['coverage_gap', '기록 공백'],
  ])('reads %s health as warning %s', async (health, warning) => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.stubGlobal('fetch', async () => Response.json({
      schema: 'masc.personal_tool_activity.v1', keeper: 'art', health, scanned: 0, entries: [],
    }))
    const art: TimelineSource = { name: 'art', ownership: { kind: 'operator' }, connections: [] }
    const page = await readPersonalCalls(art, 50, new AbortController().signal)
    expect(page.warning).toBe(warning)
  })

  it('still rejects a health value the server does not send', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.stubGlobal('fetch', async () => Response.json({
      schema: 'masc.personal_tool_activity.v1', keeper: 'art', health: 'live', scanned: 0, entries: [],
    }))
    const art: TimelineSource = { name: 'art', ownership: { kind: 'operator' }, connections: [] }
    await expect(readPersonalCalls(art, 50, new AbortController().signal)).rejects.toThrow()
  })

  it('reads a period of personal calls and refuses newest calls in its place', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const asked: string[] = []
    let reply: Record<string, unknown> = {
      schema: 'masc.personal_tool_activity.v1', keeper: 'art', health: 'ok', scanned: 1, entries: [],
      window: { from: 100, until: 200, truncated: true },
    }
    vi.stubGlobal('fetch', async (url: string) => { asked.push(url); return Response.json(reply) })
    const art: TimelineSource = { name: 'art', ownership: { kind: 'operator' }, connections: [] }
    const period = { from: 100, until: 200 }
    const page = await readPersonalCalls(art, 50, new AbortController().signal, period)
    expect(asked[0]).toContain('/api/v1/external-activity/mine/calls?keeper=art&limit=50&from=100&until=200')
    // One row under the limit is still a cut period when the server says so.
    expect(page.full).toBe(true)
    reply = { ...reply, window: undefined }
    await expect(readPersonalCalls(art, 50, new AbortController().signal, period)).rejects.toThrow()

    // The log itself begins within the period.
    const range = { kind: 'calls', keeper: 'art', ...period } as const
    reply = { ...reply, scanned: 0, window: { ...period, scope: 'connector_calls', truncated: false, ledger_from: 150 } }
    const begun = await readPersonalCalls(art, 50, new AbortController().signal, range)
    expect(begun.keptFrom).toBe(150)
    expect(begun.warning).toBeTruthy()
    reply = { ...reply, window: { ...period, scope: 'connector_calls', truncated: false, ledger_from: 90 } }
    expect(await readPersonalCalls(art, 50, new AbortController().signal, range)).toMatchObject({ keptFrom: undefined, warning: undefined })
  })
})

describe('Timeline original identity', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    vi.useRealTimers()
    resetAuthStateForTests()
  })
  it.each([
    ['wrong Keeper', 'other', 'shared', 0],
    ['missing Keeper', undefined, 'shared', 0],
    ['wrong execution', 'studio', 'different', 0],
    ['missing execution', 'studio', undefined, 0],
    ['noninitial offset', 'studio', 'shared', 7],
  ])('rejects %s before rendering or caching a service response', async (_, keeper, execution, offset) => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.stubGlobal('fetch', async () => Response.json({
      keeper, state: 'page', execution_id: execution, page: { content: 'unrelated', eof: true, offset },
    }))
    const response = await fetchKeeperToolResultApi('studio', 'shared')
    expect(response.ok).toBe(false)
  })

  it('refuses calls the server answered for another Keeper', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let keeper = 'studio'
    vi.stubGlobal('fetch', async (url: string) =>
      toolCallsReply({ ...toolCallsRead(url)!, keeper }, { calls: [{ tool: 'notion_notion-search' }] }))
    expect((await readKeeperToolCalls('art', 50)).ok).toBe(false)
    keeper = 'art'
    expect(await readKeeperToolCalls('art', 50)).toMatchObject({ ok: true, value: { entries: [{ keeper: 'art' }] } })
  })

  it('asks for exactly the calls it was told to and reads how complete they are', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const asked: unknown[] = []
    const answers: StubCalls = { calls: [{ tool: 'notion_notion-search', ts: 150 }], truncated: true, ledgerFrom: 120, clockReversed: true }
    vi.stubGlobal('fetch', async (url: string) => {
      const read = toolCallsRead(url)!
      asked.push(read)
      return toolCallsReply(read, read.kind === 'turn' ? { ...answers, from: 140, until: 160 } : answers)
    })
    const range = { from: 100, until: 200 }
    const failures = { kind: 'failures', keeper: 'art', ...range } as const
    const linked = { kind: 'turn', keeper: 'art', turnRef: 'trace#7', from: 140, until: 160 } as const
    const pageOf = async (period?: TimelinePeriod) => {
      const pages: KeeperCalls[] = []
      await readConnectorCalls(sources.slice(0, 1), 50, new AbortController().signal, page => pages.push(page),
        (name, limit, signal) => readKeeperToolCalls(name, limit, signal, period))
      return pages
    }
    // One row under the limit is still a cut period when the server says so.
    expect(await pageOf(range)).toMatchObject([{ name: 'art', full: true }])
    expect(await pageOf(failures)).toMatchObject([{ name: 'art', full: true, warning: '기간 시작부터 보관된 기록이 없습니다.' }])
    expect(await pageOf(linked)).toMatchObject([{ name: 'art', full: true, clockReversed: true }])
    expect(await pageOf({ kind: 'failure-turn', keeper: 'art', turnRef: 'trace#7', back: failures }))
      .toMatchObject([{ name: 'art', clockReversed: true }])
    expect(await pageOf()).toMatchObject([{ name: 'art', full: false }])
    expect(asked).toMatchObject([
      { kind: 'between', ...range }, { kind: 'failures', ...range },
      { kind: 'turn', turnRef: 'trace#7' }, { kind: 'turn', turnRef: 'trace#7' }, { kind: 'recent', limit: 50 },
    ])
    // A link that names other times than the log's is not this turn's.
    expect((await readKeeperToolCalls('art', 50, undefined, { ...linked, until: 161 })).ok).toBe(false)
  })

  it('does not read an unfinished or missing turn as one without calls', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.stubGlobal('fetch', async () => Response.json({ data: { keeperTurnToolCalls: null } }))
    const turn = { kind: 'turn', keeper: 'art', turnRef: 'trace#8', from: 1, until: 2 } as const
    expect((await readKeeperToolCalls('art', 50, undefined, turn)).ok).toBe(false)
  })

  it('tells a stored result from text that only looks like one', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const stored = { sha256: 'a'.repeat(64), bytes: 2048, mime: 'text/plain', preview: 'head' }
    const text = JSON.stringify({ _blob: stored })
    vi.stubGlobal('fetch', async (url: string) => toolCallsReply(toolCallsRead(url)!, {
      calls: [{ output: text, storedOutput: stored }, { output: text }],
    }))
    const answer = await readKeeperToolCalls('art', 50)
    expect(answer.ok && answer.value.entries.map(entry => entry.output)).toEqual([{ _blob: stored }, text])
  })

  it('releases list and result reads on the Dashboard GET timeout', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.useFakeTimers()
    vi.stubGlobal('fetch', (_url: string, init: RequestInit) => new Promise<Response>((_, reject) => {
      init.signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
    }))
    const ctrl = new AbortController()
    const history = readKeeperToolCalls('art', 50, ctrl.signal)
    const result = timelinePageReader(ctrl.signal).read('art', 'x', 16384, ctrl.signal)
    await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS + 1)
    expect(await history).toMatchObject({ ok: false, error: { kind: 'timeout' } })
    expect(await result).toMatchObject({ ok: false, error: { kind: 'timeout' } })
  })

  it('does not append a continuation that lost the original source', () => {
    const page = applyToolResultPage({
      status: 'loaded', rawContent: 'abc', displayContent: 'abc', nextOffset: 3, sourceId: 'stored', eof: false,
    }, {
      state: 'page', executionId: 'shared', content: 'unexpected', recordedBytes: 13, totalBytes: 13,
      offset: 3, nextOffset: 13, encoding: 'utf-8', isError: false, eof: true,
    }, { append: true })
    expect(page.loadMoreConflict).toBe(true)
    expect(page.rawContent).toBe('abc')
  })
})
