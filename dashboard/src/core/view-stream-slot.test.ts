import { observerHeaders } from '../../fixtures/observer/headers'
import { OBSERVER_INSTANCE_HEADER } from '../lib/observer-protocol'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { effect } from '@preact/signals'
import {
  authSession,
  bootstrapAuthSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
} from './auth'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../test-support/auth-session'
import {
  extractObserverTopics,
  getObserverSseInstanceId,
  markStreamGap,
  markViewSynced,
  observerConnected,
  observerLastEventId,
  observerSseInstanceId,
  observerFrame,
  resetObserverStateForTests,
  resolveObserverEndpoint,
  startObserverStream,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  viewProvenance,
} from './observer'
import { resourceCache } from './resource-cache'
import { loadRuntimeAccounts } from '../workspaces/runtime/operator-accounts-read'
import { ok } from '../lib/result'
import {
  CROSSHAIR_SYNC_KEY,
  getUPlotSync,
  publishCrosshair,
  resetTimeWindowForTests,
  setTimeWindow,
  timeWindow,
  timeWindowProviderDays,
  timeWindowSeconds,
  crosshairCursor,
} from './time-window'
import {
  acquireViewStream,
  activeViewStreamKey,
  getViewStreamGeneration,
  releaseAllViewStreams,
  viewStreamPaused,
} from './view-stream-slot'

const encoder = new TextEncoder()

/** Serves an observer stream that stays open, so the next start resumes it without a gap. */
function serveOpenObserverStream(body: string, headers: HeadersInit): void {
  void startObserverStream({
    fetchImpl: async () => new Response(
      new ReadableStream<Uint8Array>({ start(controller) { controller.enqueue(encoder.encode(body)) } }),
      { headers },
    ),
    autoReconnect: false,
  })
}

const resumedHeaders = { ...observerHeaders, 'x-masc-sse-replay': 'resumed' }

function setDocumentHidden(hidden: boolean): void {
  Object.defineProperty(document, 'hidden', { configurable: true, value: hidden })
  Object.defineProperty(document, 'visibilityState', {
    configurable: true,
    value: hidden ? 'hidden' : 'visible',
  })
  document.dispatchEvent(new Event('visibilitychange'))
}

describe('core/view-stream-slot (2+1 SSE invariant)', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    releaseAllViewStreams()
    setDocumentHidden(false)
  })

  afterEach(() => {
    releaseAllViewStreams()
    setDocumentHidden(false)
    resetAuthStateForTests()
  })

  it('preempts the prior view stream immediately and bumps monotonic generation', () => {
    const signals: AbortSignal[] = []
    const cleanups: string[] = []

    const h1 = acquireViewStream('keeper:sangsu', (sig) => {
      signals.push(sig)
      return () => cleanups.push('h1')
    })
    const gen1 = h1.generation
    expect(activeViewStreamKey.value).toBe('keeper:sangsu')
    expect(signals[0]!.aborted).toBe(false)

    const h2 = acquireViewStream('logs:tail', (sig) => {
      signals.push(sig)
      return () => cleanups.push('h2')
    })
    expect(signals[0]!.aborted).toBe(true)
    expect(cleanups).toEqual(['h1'])
    expect(activeViewStreamKey.value).toBe('logs:tail')
    expect(h2.generation).toBeGreaterThan(gen1)
    expect(getViewStreamGeneration()).toBe(h2.generation)

    // Releasing an already-preempted handle is a safe no-op
    h1.release()
    expect(activeViewStreamKey.value).toBe('logs:tail')

    h2.release()
    expect(signals[1]!.aborted).toBe(true)
    expect(cleanups).toEqual(['h1', 'h2'])
    expect(activeViewStreamKey.value).toBeNull()
  })

  it('auto-pauses on document.hidden and reconnects when visible again', () => {
    const connectSpy = vi.fn((_sig: AbortSignal) => {})
    const handle = acquireViewStream('trace:live', connectSpy)
    expect(connectSpy).toHaveBeenCalledTimes(1)
    expect(viewStreamPaused.value).toBe(false)

    setDocumentHidden(true)
    expect(viewStreamPaused.value).toBe(true)
    expect(connectSpy.mock.calls[0]![0].aborted).toBe(true)

    setDocumentHidden(false)
    expect(viewStreamPaused.value).toBe(false)
    expect(connectSpy).toHaveBeenCalledTimes(2)
    expect(connectSpy.mock.calls[1]![0].aborted).toBe(false)
    handle.release()
  })

  it('auto-releases active view stream when sessionEpoch advances', () => {
    let aborted = false
    acquireViewStream('keeper:live', (sig) => {
      sig.addEventListener('abort', () => { aborted = true })
    })
    expect(activeViewStreamKey.value).toBe('keeper:live')

    bumpSessionEpoch()
    expect(aborted).toBe(true)
    expect(activeViewStreamKey.value).toBeNull()
  })

  it('cleans up controller and slot state if connect throws synchronously', () => {
    const captured: AbortSignal[] = []
    expect(() =>
      acquireViewStream('broken:stream', (sig) => {
        captured.push(sig)
        throw new Error('sync connect failure')
      }),
    ).toThrow('sync connect failure')

    expect(captured[0]?.aborted).toBe(true)
    expect(activeViewStreamKey.value).toBeNull()

    // Slot remains healthy for subsequent views
    const h = acquireViewStream('healthy:stream', () => {})
    expect(activeViewStreamKey.value).toBe('healthy:stream')
    h.release()
  })
})

describe('core/observer & core/time-window', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetTimeWindowForTests('24h')
    resourceCache.clearAll()
  })

  afterEach(() => {
    resetObserverStateForTests()
    resetAuthStateForTests()
    resetTimeWindowForTests('24h')
    resourceCache.clearAll()
  })

  it('refreshes a published Dashboard observation without reloading Fleet slots for preview frames', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const gate = vi.fn(async () => ok('gate snapshot'))
    const fleet = vi.fn(async () => ok('fleet slots'))
    const gateRead = () => resourceCache.fetch('gate:queue', gate, { topics: ['gate'], reason: 'sse' })
    const fleetRead = () => resourceCache.fetch('keepers:roster', fleet, { topics: ['keeper', 'keeper_turn'], reason: 'sse' })
    // The stream is live before the reads, and each later batch resumes it from
    // its cursor, so only the frames themselves invalidate.
    serveOpenObserverStream('id: 1\ndata: {}\n\n', observerHeaders)
    await vi.waitFor(() => expect(observerLastEventId.value).toBe('1'))
    await Promise.all([gateRead(), fleetRead()])

    const observation = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'gate', scope: 'workspace' }
    const preview = { type: 'keeper_turn_preview_changed', name: 'alpha', observation: { owner_key: 'owner', preview: { revision: 3 } } }
    let lastId = 1
    const send = async (...payloads: unknown[]) => {
      const body = payloads.map((data) => {
        lastId += 1
        return `id: ${lastId}\ndata: ${JSON.stringify(data)}\n\n`
      }).join('')
      serveOpenObserverStream(body, resumedHeaders)
      await vi.waitFor(() => expect(observerLastEventId.value).toBe(String(lastId)))
    }
    await send(preview, preview, { jsonrpc: '2.0', method: 'notifications/message', params: observation })
    await Promise.all([gateRead(), fleetRead()])
    expect({ gateReads: gate.mock.calls.length, fleetReads: fleet.mock.calls.length }).toEqual({ gateReads: 2, fleetReads: 1 })

    await send(observation, { type: 'keeper_turn_changed', name: 'alpha' })
    await Promise.all([gateRead(), fleetRead()])
    expect({ gateReads: gate.mock.calls.length, fleetReads: fleet.mock.calls.length }).toEqual({ gateReads: 3, fleetReads: 2 })
  })

  it('re-reads the operator accounts on a usage report or a config commit, not on a standing change', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const originalFetch = globalThis.fetch
    let accountReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!String(input).startsWith('/api/v1/runtime/accounts')) return new Response('{}', { status: 404 })
      accountReads += 1
      return new Response(JSON.stringify({
        generated_at_iso: '2026-12-03T00:00:00Z',
        source: '/api/v1/runtime/accounts',
        provider_usage_windows_since: 1_700_000_000,
        provider_usage_windows: [],
      }), { status: 200, headers: { 'Content-Type': 'application/json' } })
    }) as typeof fetch
    try {
      // The stream is live before the read, and each later batch resumes it
      // from its cursor, so only the frames themselves invalidate.
      serveOpenObserverStream('id: 1\ndata: {}\n\n', observerHeaders)
      await vi.waitFor(() => expect(observerLastEventId.value).toBe('1'))
      await loadRuntimeAccounts('sse')
      expect(accountReads).toBe(1)

      let lastId = 1
      const send = async (data: unknown) => {
        lastId += 1
        serveOpenObserverStream(`id: ${lastId}\ndata: ${JSON.stringify(data)}\n\n`, resumedHeaders)
        await vi.waitFor(() => expect(observerLastEventId.value).toBe(String(lastId)))
      }
      const accountsEntry = () => resourceCache.peek<unknown>('runtime:accounts')

      // A rest starting or ending: the server publishes the runtime document's
      // observation and the raw standing dataset.
      await send({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'runtime_resolved', scope: ['workspace'] })
      await send({ type: 'workspace_dataset_changed', dataset: 'provider_standing' })
      expect(accountsEntry()).toMatchObject({ kind: 'value', stale: false })
      await loadRuntimeAccounts('sse')
      expect(accountReads).toBe(1)

      await send({ type: 'runtime_config_changed', ts_unix: 1_700_000_100 })
      expect(accountsEntry()).toMatchObject({ kind: 'value', stale: true })
      await loadRuntimeAccounts('sse')
      expect(accountReads).toBe(2)

      await send({ type: 'workspace_dataset_changed', dataset: 'provider_usage' })
      expect(accountsEntry()).toMatchObject({ kind: 'value', stale: true })
      await loadRuntimeAccounts('sse')
      expect(accountReads).toBe(3)
    } finally {
      globalThis.fetch = originalFetch
    }
  })

  it('selects /api/v1/auth/events for Admin and Worker and denies Player and signed-out sessions', () => {
    const adminEndpoint = resolveObserverEndpoint(makeSignedInSession({ role: 'admin' }))
    expect(adminEndpoint?.url).toBe('/api/v1/auth/events')
    expect(adminEndpoint?.headers.Authorization).toBeUndefined()

    const workerEndpoint = resolveObserverEndpoint(makeSignedInSession({ role: 'worker' }))
    expect(workerEndpoint?.url).toBe('/api/v1/auth/events')
    expect(workerEndpoint?.headers.Authorization).toBeUndefined()

    expect(resolveObserverEndpoint(makePlayerSession())).toBeNull()
    expect(resolveObserverEndpoint(makeSignedOutSession())).toBeNull()
  })

  it('parses SSE frames and transitions provenance to STREAM_GAP on observer_resync_required', async () => {
    const parsed = observerFrame('board_changed', '{"type":"board_changed"}', '99')
    expect(parsed?.id).toBe('99')
    expect(parsed?.event).toBe('board_changed')

    // JSON-RPC framed notifications/board carrying params.type or params.event_type
    const jsonRpcFrame = observerFrame(
      'message', '{"jsonrpc":"2.0","method":"notifications/board","params":{"type":"board_changed","event_type":"post_created"}}', '100',
    )
    expect(extractObserverTopics(jsonRpcFrame)).toEqual(
      expect.arrayContaining(['notifications/board', 'board_changed', 'post_created']),
    )

    // Verify JSON-RPC observer frame invalidates matching ResourceCache topics live
    await resourceCache.fetch('board:feed', async () => ok({ posts: 1 }), {
      ttlMs: 60_000,
      topics: ['board_changed'],
    })
    const boardSig = resourceCache.observe<{ posts: number }>('board:feed')
    expect(boardSig.value.kind === 'value' && boardSig.value.stale).toBe(false)

    const fresh = new Response(
      'id: 10\nevent: message\ndata: {"jsonrpc":"2.0","method":"notifications/board","params":{"type":"board_changed"}}\n\n',
      { headers: observerHeaders },
    )
    const afterGap = new Response(
      'event: observer_resync_required\ndata: {"type":"observer_resync_required","reason":"replay_gap","last_event_id":10,"missed_through":12}\n\n',
      { headers: { ...observerHeaders, 'x-masc-sse-replay': 'resumed-after-gap', 'x-masc-sse-replay-missed-through': '12' } },
    )
    const responses = [fresh, afterGap]

    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return new Response(JSON.stringify({ account_mode: 'Multi_account' }))
      if (url === '/auth/session') {
        return new Response(
          JSON.stringify({ user_id: 'acct-1', expires_at_ms: 1_800_000_000_000, csrf_token: 'c1', reads_shared_source: false }),
        )
      }
      if (url === '/api/v1/auth/whoami') {
        return new Response(
          JSON.stringify({ principal: { kind: 'human', id: 'acct-1' }, role: 'admin' }),
        )
      }
      if (url === '/api/v1/auth/events') {
        return responses.shift()!
      }
      throw new Error(`unexpected ${url}`)
    })

    await bootstrapAuthSession({ fetchImpl: fetchMock as unknown as typeof fetch })
    const resyncReasons: string[] = []
    const unsub = subscribeObserverResync((r) => resyncReasons.push(r))

    const opts = { fetchImpl: fetchMock, autoReconnect: false }
    await startObserverStream(opts)
    await startObserverStream(opts)
    unsub()

    expect(observerLastEventId.value).toBe('10')
    expect(boardSig.value.kind === 'value' && boardSig.value.stale).toBe(true)
    expect(viewProvenance.value).toBe('STREAM_GAP')
    expect(resyncReasons).toContain('observer_resync_required')
    expect(observerConnected.value).toBe(false)
  })

  it('syncs TimeWindow with URL ?win=, maps provider days, and shares uPlot crosshair bus', () => {
    setTimeWindow('7d')
    expect(timeWindow.value).toBe('7d')
    expect(window.location.search).toContain('win=7d')
    expect(timeWindowSeconds('7d')).toBe(7 * 86_400)
    expect(timeWindowProviderDays('24h')).toBe(1)
    expect(timeWindowProviderDays('7d')).toBe(7)
    expect(timeWindowProviderDays('30d')).toBe(14)

    publishCrosshair(1_700_000_123, 'cost-chart')
    expect(crosshairCursor.value).toEqual({ timestamp: 1_700_000_123, sourceId: 'cost-chart' })

    const syncSpy = vi.fn((key: string) => ({ key }))
    const s1 = getUPlotSync({ sync: syncSpy })
    const s2 = getUPlotSync({ sync: syncSpy })
    expect(s1).toBe(s2)
    expect(syncSpy).toHaveBeenCalledTimes(1)
    expect(syncSpy).toHaveBeenCalledWith(CROSSHAIR_SYNC_KEY)
  })

  it('resumes /api/v1/auth/events with its issuing instance and rejects an unscoped response before dispatch', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const requests: Headers[] = []
    const frames = vi.fn()
    const unsubscribe = subscribeObserverFrames(frames)
    const connect = (headers: HeadersInit, id: number) => startObserverStream({
      fetchImpl: async (_url, init) => {
        requests.push(new Headers(init?.headers))
        return new Response(`id: ${id}\ndata: {}\n\n`, { headers })
      },
      autoReconnect: false,
    })
    try {
      await connect(observerHeaders, 1)
      await connect({ ...observerHeaders, 'x-masc-sse-replay': 'resumed' }, 2)
      expect(observerLastEventId.value).toBe('2')
      await connect({ 'Content-Type': 'text/event-stream' }, 3)
      expect(requests.map(h => [h.get('Last-Event-ID'), h.get(OBSERVER_INSTANCE_HEADER)])).toEqual([
        [null, null], ['1', 'test-observer'], ['2', 'test-observer'],
      ])
      expect(frames).toHaveBeenCalledTimes(2)
      expect(observerLastEventId.value).toBeNull()
      expect(viewProvenance.value).toBe('STREAM_GAP')
    } finally {
      unsubscribe()
    }
  })

  it('starts a fresh observer after switching accounts even when the same server instance serves both', async () => {
    const session = makeSignedInSession({ accountId: 'first', role: 'worker', displayName: 'First', csrfToken: 'csrf-1' })
    const fetchMock = vi.fn(async (_url: RequestInfo | URL, _init?: RequestInit) =>
      new Response('id: 41\ndata: {}\n\n', { headers: observerHeaders }))
    authSession.value = session
    await startObserverStream({ fetchImpl: fetchMock, autoReconnect: false })
    expect(observerLastEventId.value).toBe('41')

    bumpSessionEpoch()
    authSession.value = { ...session, accountId: 'second', csrfToken: 'csrf-2' }
    await startObserverStream({ fetchImpl: fetchMock, autoReconnect: false })
    expect(fetchMock.mock.calls[1]?.[0]).toBe('/api/v1/auth/events')
    const headers = new Headers(fetchMock.mock.calls[1]?.[1]?.headers)
    expect(headers.has('Last-Event-ID')).toBe(false)
    expect(headers.has(OBSERVER_INSTANCE_HEADER)).toBe(false)
    expect(observerLastEventId.value).toBe('41')
  })

  it('tells views that read before a fresh stream to read again, and not after a clean resume', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const reads = vi.fn()
    const unsubscribe = subscribeObserverReconnect(reads)
    try {
      serveOpenObserverStream('id: 1\ndata: {}\n\n', observerHeaders)
      await vi.waitFor(() => expect(observerLastEventId.value).toBe('1'))
      expect(reads).toHaveBeenCalledTimes(1)

      serveOpenObserverStream('id: 2\ndata: {}\n\n', resumedHeaders)
      await vi.waitFor(() => expect(observerLastEventId.value).toBe('2'))
      expect(reads).toHaveBeenCalledTimes(1)

      serveOpenObserverStream('id: 6\ndata: {}\n\n', {
        ...observerHeaders, 'x-masc-sse-replay': 'resumed-after-gap', 'x-masc-sse-replay-missed-through': '5',
      })
      await vi.waitFor(() => expect(observerLastEventId.value).toBe('6'))
      expect(reads).toHaveBeenCalledTimes(2)
    } finally {
      unsubscribe()
    }
  })

  it('marks what was read before a fresh stream stale, and keeps reads after a clean resume', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const loader = vi.fn(async () => ok('snapshot'))
    const read = () => resourceCache.fetch('fresh:entry', loader, { ttlMs: 60_000, topics: ['fresh_entry'], reason: 'sse' })
    await read()
    serveOpenObserverStream('id: 1\ndata: {}\n\n', observerHeaders)
    await vi.waitFor(() => expect(observerLastEventId.value).toBe('1'))
    await read()
    expect(loader).toHaveBeenCalledTimes(2)

    serveOpenObserverStream('id: 2\ndata: {}\n\n', resumedHeaders)
    await vi.waitFor(() => expect(observerLastEventId.value).toBe('2'))
    await read()
    expect(loader).toHaveBeenCalledTimes(2)
  })

  it('tells views to read again when the stream starts fresh after a session change', async () => {
    const session = makeSignedInSession({ accountId: 'first', role: 'worker', displayName: 'First', csrfToken: 'csrf-1' })
    authSession.value = session
    serveOpenObserverStream('id: 41\ndata: {}\n\n', observerHeaders)
    await vi.waitFor(() => expect(observerLastEventId.value).toBe('41'))

    const reads = vi.fn()
    const unsubscribe = subscribeObserverReconnect(reads)
    const fetchMock = vi.fn(async (_url: RequestInfo | URL, _init?: RequestInit) =>
      new Response('id: 7\ndata: {}\n\n', { headers: observerHeaders }))
    try {
      bumpSessionEpoch()
      expect(viewProvenance.value).toBe('SNAPSHOT')
      authSession.value = { ...session, accountId: 'second', csrfToken: 'csrf-2' }
      await startObserverStream({ fetchImpl: fetchMock, autoReconnect: false })
      expect(new Headers(fetchMock.mock.calls[0]?.[1]?.headers).has('Last-Event-ID')).toBe(false)
      expect(reads).toHaveBeenCalledTimes(1)
    } finally {
      unsubscribe()
    }
  })

  it('captures x-masc-sse-instance-id response header from observer stream, clears it on EOF/idle-timeout and sessionEpoch bump', async () => {
    let streamCtrl!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        streamCtrl = controller
      },
    })

    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(stream, {
          status: 200,
          headers: {
            ...observerHeaders,
            [OBSERVER_INSTANCE_HEADER]: 'rt-inst-8935.epoch-4',
          },
        })
      }
      throw new Error(`unexpected ${url}`)
    })

    authSession.value = makeSignedInSession({ role: 'admin' })
    const streamPromise = startObserverStream({
      fetchImpl: fetchMock as unknown as typeof fetch,
      autoReconnect: false,
    })
    await new Promise((r) => setTimeout(r, 10))

    expect(observerSseInstanceId.value).toBe('rt-inst-8935.epoch-4')
    expect(getObserverSseInstanceId()).toBe('rt-inst-8935.epoch-4')

    // Closing the observer stream clears stale sseInstanceId immediately
    streamCtrl.close()
    await streamPromise
    expect(observerSseInstanceId.value).toBeNull()
    expect(getObserverSseInstanceId()).toBeNull()

    // Bumping sessionEpoch also clears an active observerSseInstanceId
    let openCtrl!: ReadableStreamDefaultController<Uint8Array>
    const openStream = new ReadableStream<Uint8Array>({
      start(controller) { openCtrl = controller },
    })
    const openPromise = startObserverStream({
      fetchImpl: vi.fn(async () => new Response(openStream, {
        status: 200,
        headers: {
          ...observerHeaders,
          [OBSERVER_INSTANCE_HEADER]: 'rt-inst-8935.epoch-5',
        },
      })) as unknown as typeof fetch,
      autoReconnect: false,
    })
    await new Promise((r) => setTimeout(r, 10))
    expect(observerSseInstanceId.value).toBe('rt-inst-8935.epoch-5')
    bumpSessionEpoch()
    expect(observerSseInstanceId.value).toBeNull()
    expect(getObserverSseInstanceId()).toBeNull()
    try { openCtrl.close() } catch { /* already closed */ }
    await openPromise
  })

  it('preserves STREAM_GAP across markViewSynced, extracts dataset topics, and auto-reconnects after drop', async () => {
    // 1. markViewSynced must not erase STREAM_GAP while disconnected
    markStreamGap('observer_disconnected')
    expect(viewProvenance.value).toBe('STREAM_GAP')
    markViewSynced()
    expect(viewProvenance.value).toBe('STREAM_GAP')

    // 2. extractObserverTopics extracts server dataset, topic, payload.topic + maps aliases
    const dsFrame = observerFrame(
      'workspace_dataset_changed', '{"dataset":"provider_standing","type":"keeper_row_changed","topic":"scheduled_automation","payload":{"topic":"keeper_tool_approval_mode_changed"}}',
    )
    expect(extractObserverTopics(dsFrame)).toEqual(
      expect.arrayContaining([
        'workspace_dataset_changed',
        'provider_standing',
        'keeper_row_changed',
        'scheduled_automation',
        'schedules',
        'keeper_tool_approval_mode_changed',
        'keeper',
        'provider',
        'quota',
        'tool_approval',
      ]),
    )

    // 3. Auto-reconnect schedules a retry after transient drop and restores LIVE SSE
    let calls = 0
    const fetchMock = vi.fn(async () => {
      calls += 1
      if (calls === 1) {
        return new Response(null, { status: 503 })
      }
      const stream = new ReadableStream<Uint8Array>({
        start(controller) {
          controller.enqueue(new TextEncoder().encode(': keepalive\n\n'))
        },
      })
      return new Response(stream, {
        status: 200,
        headers: observerHeaders,
      })
    })

    authSession.value = makeSignedInSession({ role: 'admin' })
    await startObserverStream({
      fetchImpl: fetchMock as unknown as typeof fetch,
      reconnectBaseDelayMs: 15,
    })
    expect(calls).toBe(1)
    expect(viewProvenance.value).toBe('STREAM_GAP')

    await new Promise((r) => setTimeout(r, 60))
    expect(calls).toBe(2)
    expect(observerConnected.value).toBe(true)
    expect(viewProvenance.value).toBe('LIVE SSE')
  })

  it('retries a malformed first observer handshake with no cursor', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchMock = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(new Response('', { headers: { 'Content-Type': 'text/event-stream' } }))
      .mockResolvedValueOnce(new Response(new ReadableStream(), { headers: observerHeaders }))
    vi.useFakeTimers()
    try {
      await startObserverStream({ fetchImpl: fetchMock })
      expect(viewProvenance.peek()).toBe('STREAM_GAP')
      await vi.advanceTimersByTimeAsync(999)
      expect(fetchMock).toHaveBeenCalledTimes(1)
      await vi.advanceTimersByTimeAsync(1)
      expect(fetchMock).toHaveBeenCalledTimes(2)
      expect(new Headers(fetchMock.mock.calls[1]?.[1]?.headers).has('Last-Event-ID')).toBe(false)
      expect(observerConnected.peek()).toBe(true)
    } finally {
      resetObserverStateForTests()
      vi.useRealTimers()
    }
  })

  it('keeps a server retry floor beyond a single browser timer and cancels it on epoch change', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchMock = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(new Response('retry: 2147483650\n\n', { headers: observerHeaders }))
    vi.useFakeTimers()
    try {
      await startObserverStream({ fetchImpl: fetchMock })
      await vi.advanceTimersByTimeAsync(2_147_483_648)
      expect(fetchMock).toHaveBeenCalledTimes(1)
      bumpSessionEpoch()
      await vi.advanceTimersByTimeAsync(5)
      expect(fetchMock).toHaveBeenCalledTimes(1)
    } finally {
      resetObserverStateForTests()
      vi.useRealTimers()
    }
  })

  it('honors the server retry hint and increases the delay across failed reconnects', async () => {
    const fetchMock = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(new Response('retry: 3000\n\n', { headers: observerHeaders }))
      .mockImplementation(async () => new Response(null, { status: 503 }))
    authSession.value = makeSignedInSession({ role: 'admin' })

    vi.useFakeTimers()
    try {
      await startObserverStream({ fetchImpl: fetchMock })
      await vi.advanceTimersByTimeAsync(2_999)
      expect(fetchMock).toHaveBeenCalledTimes(1)
      await vi.advanceTimersByTimeAsync(1)
      expect(fetchMock).toHaveBeenCalledTimes(2)
      await vi.advanceTimersByTimeAsync(3_000)
      expect(fetchMock).toHaveBeenCalledTimes(3)
      await vi.advanceTimersByTimeAsync(3_999)
      expect(fetchMock).toHaveBeenCalledTimes(3)
      await vi.advanceTimersByTimeAsync(1)
      expect(fetchMock).toHaveBeenCalledTimes(4)
    } finally {
      resetObserverStateForTests()
      vi.useRealTimers()
    }
  })

  it('does not coalesce post-invalidation reconnect fetch into stale in-flight request or clear invalidation on stale arrival', async () => {
    let resolveStale!: (v: ReturnType<typeof ok<string>>) => void
    const stalePromise = new Promise<ReturnType<typeof ok<string>>>((resolve) => {
      resolveStale = resolve
    })
    let staleAborted = false
    let fetchCount = 0

    // 1. Pre-reconnect in-flight request begins while SSE is disconnected
    const p1 = resourceCache.fetch(
      'inbox:snapshot',
      (signal) => {
        fetchCount += 1
        signal.addEventListener('abort', () => { staleAborted = true })
        return stalePromise
      },
      { ttlMs: 60_000, topics: ['approval', 'ask'], reason: 'mount' },
    )
    expect(fetchCount).toBe(1)

    // 2. Observer reconnect calls invalidateAll(), then listener immediately requests a fresh read
    resourceCache.invalidateAll()
    const p2 = resourceCache.fetch(
      'inbox:snapshot',
      async () => {
        fetchCount += 1
        return ok('fresh-after-reconnect')
      },
      { ttlMs: 60_000, topics: ['approval', 'ask'], reason: 'sse' },
    )

    // Must NOT coalesce into p1; must abort p1 and issue fetch #2
    expect(fetchCount).toBe(2)
    expect(staleAborted).toBe(true)

    const freshObs = await p2
    expect(freshObs.kind === 'value' && freshObs.data).toBe('fresh-after-reconnect')
    expect(freshObs.kind === 'value' && freshObs.stale).toBe(false)

    // Even if the stale pre-disconnect response resolves late, it must NOT overwrite fresh state
    resolveStale(ok('stale-during-disconnect'))
    await p1
    const afterLate = resourceCache.peek<string>('inbox:snapshot')
    expect(afterLate?.kind === 'value' && afterLate.data).toBe('fresh-after-reconnect')
    expect(afterLate?.kind === 'value' && afterLate.stale).toBe(false)

    // 3. Also verify: if an in-flight request started BEFORE invalidation settles BEFORE
    // any new fetch is requested, it must remain marked stale/invalidated so the next fetch still runs.
    let resolveMid!: (v: ReturnType<typeof ok<string>>) => void
    const midPromise = new Promise<ReturnType<typeof ok<string>>>((resolve) => {
      resolveMid = resolve
    })
    const p3 = resourceCache.fetch(
      'inbox:mid',
      () => midPromise,
      { ttlMs: 60_000, topics: ['approval'], reason: 'mount' },
    )
    resourceCache.invalidateTopic('approval')
    resolveMid(ok('pre-invalidation-payload'))
    const midObs = await p3
    expect(midObs.kind === 'value' && midObs.stale).toBe(true)

    let postCalls = 0
    const postObs = await resourceCache.fetch(
      'inbox:mid',
      async () => {
        postCalls += 1
        return ok('post-invalidation-payload')
      },
      { ttlMs: 60_000, topics: ['approval'], reason: 'sse' },
    )
    expect(postCalls).toBe(1)
    expect(postObs.kind === 'value' && postObs.data).toBe('post-invalidation-payload')
    expect(postObs.kind === 'value' && postObs.stale).toBe(false)
  })
  it('enforces x-masc-sse-idle-timeout-ms, clears sseInstanceId on idle timeout, and expands new runtime/addon topic aliases', async () => {
    const stalledStream = new ReadableStream<Uint8Array>({
      start() { /* intentionally never emits or closes */ },
    })
    authSession.value = makeSignedInSession({ role: 'admin' })
    await startObserverStream({
      fetchImpl: vi.fn(async () => new Response(stalledStream, {
        status: 200,
        headers: {
          ...observerHeaders,
          [OBSERVER_INSTANCE_HEADER]: 'inst-idle-1',
          'x-masc-sse-idle-timeout-ms': '25',
        },
      })) as unknown as typeof fetch,
      autoReconnect: false,
    })
    expect(observerConnected.value).toBe(false)
    expect(observerSseInstanceId.value).toBeNull()
    expect(viewProvenance.value).toBe('STREAM_GAP')

    const frame = observerFrame(
      'workspace_dataset_changed', '{"datasets":["runtime_resolved","lane_addon_asks_changed","gate_connector_changed","ide_presence","model_metrics"]}',
    )
    expect(extractObserverTopics(frame)).toEqual(
      expect.arrayContaining(['runtime', 'config', 'lane_addon', 'connectors', 'clients', 'keeper_costs']),
    )
  })

  it('batches SSE burst frames into one signal flush and prevents same-topic refetch abort storms', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    // Read after the stream is live; the burst resumes it, so only the frames invalidate.
    serveOpenObserverStream('id: 1\ndata: {}\n\n', observerHeaders)
    await vi.waitFor(() => expect(observerLastEventId.value).toBe('1'))
    let fetchCount = 0
    let abortedCount = 0
    const loader = (sig: AbortSignal) => {
      fetchCount += 1
      sig.addEventListener('abort', () => { abortedCount += 1 })
      return Promise.resolve(ok(`snap-${fetchCount}`))
    }
    await resourceCache.fetch('keepers:burst', loader, { ttlMs: 60_000, topics: ['keeper_turn'] })
    expect(fetchCount).toBe(1)

    const cacheSig = resourceCache.observe<string>('keepers:burst')
    let effectRuns = 0
    const disposeEffect = effect(() => {
      void observerLastEventId.value
      void cacheSig.value
      effectRuns += 1
    })
    const initialRuns = effectRuns

    const unsub = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).includes('keeper_turn')) {
        void resourceCache.fetch('keepers:burst', loader, { ttlMs: 60_000, topics: ['keeper_turn'], reason: 'sse' })
      }
    })

    // Deliver 10 same-topic frames in a single SSE chunk
    const burstPayload = Array.from({ length: 10 }, (_, idx) =>
      `id: ${idx + 2}\nevent: keeper_turn_changed\ndata: {"type":"keeper_turn_changed","seq":${idx + 1}}\n\n`,
    ).join('')
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new TextEncoder().encode(burstPayload))
        controller.close()
      },
    })

    await startObserverStream({
      fetchImpl: async () => new Response(stream, {
        status: 200,
        headers: resumedHeaders,
      }),
      autoReconnect: false,
    })
    unsub()
    disposeEffect()

    // Burst invalidates ONCE before listeners run -> 1 coalesced refresh, 0 aborts!
    expect(fetchCount).toBe(2)
    expect(abortedCount).toBe(0)
    expect(observerLastEventId.value).toBe('11')
    // Effect ran once for the batched burst (+ at most 1 for the async loader completion), NOT 10+ times!
    expect(effectRuns - initialRuns).toBeLessThanOrEqual(2)
  })
})
