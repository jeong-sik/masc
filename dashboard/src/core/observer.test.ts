import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { effect } from '@preact/signals-react'
import { observerHeaders } from '../../fixtures/observer/headers'
import { ok } from '../lib/result'
import {
  authSession,
  bootstrapAuthSession,
  bumpSessionEpoch,
  canAccessMemberWorkspace,
  resetAuthStateForTests,
  sessionEpoch,
} from './auth'
import {
  extractObserverTopics,
  observerConnected,
  markViewSynced,
  observerLastEventId,
  resetObserverStateForTests,
  startObserverStream,
  stopObserverStream,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  viewProvenance,
  type ObserverFrame,
} from './observer'
import { resourceCache } from './resource-cache'

import { makeSignedInSession } from '../test-support/auth-session'

function setMemberSession(): void {
  authSession.value = makeSignedInSession({ role: 'admin' })
}

function setVisibility(state: DocumentVisibilityState): void {
  Object.defineProperty(document, 'visibilityState', {
    configurable: true,
    value: state,
  })
  Object.defineProperty(document, 'hidden', {
    configurable: true,
    value: state === 'hidden',
  })
}

async function flushMicrotasks(turns = 8): Promise<void> {
  for (let i = 0; i < turns; i += 1) {
    await Promise.resolve()
  }
}

function installManualRaf() {
  let nextId = 1
  const callbacks = new Map<number, FrameRequestCallback>()
  const cancelled: number[] = []
  const rafSpy = vi.spyOn(globalThis, 'requestAnimationFrame').mockImplementation((cb: FrameRequestCallback) => {
    const id = nextId
    nextId += 1
    callbacks.set(id, cb)
    return id
  })
  const cafSpy = vi.spyOn(globalThis, 'cancelAnimationFrame').mockImplementation((id: number) => {
    cancelled.push(id)
    callbacks.delete(id)
  })
  return {
    rafSpy,
    cafSpy,
    callbacks,
    cancelled,
    runAllFrames(timestamp = 16): void {
      const pending = Array.from(callbacks.entries())
      callbacks.clear()
      for (const [, cb] of pending) {
        cb(timestamp)
      }
    },
    restore(): void {
      rafSpy.mockRestore()
      cafSpy.mockRestore()
    },
  }
}

describe('core/observer sub-frame multi-chunk SSE coalescing', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resourceCache.clearAll()
    setVisibility('visible')
    setMemberSession()
  })

  afterEach(() => {
    resetObserverStateForTests()
    resetAuthStateForTests()
    resourceCache.clearAll()
    setVisibility('visible')
    vi.restoreAllMocks()
  })

  it('coalesces 5 back-to-back TCP SSE chunks in one frame into 1 topic invalidation and 0 HTTP aborts', async () => {
    const raf = installManualRaf()
    const encoder = new TextEncoder()
    let streamCtrl!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        streamCtrl = controller
      },
    })

    let fetchCount = 0
    let abortedCount = 0
    let resolveSseRefresh: ((value: ReturnType<typeof ok<string>>) => void) | null = null
    const loader = (sig: AbortSignal) => {
      fetchCount += 1
      sig.addEventListener('abort', () => { abortedCount += 1 })
      if (fetchCount === 1) {
        return Promise.resolve(ok('snap-1'))
      }
      // Keep the SSE-triggered refresh genuinely in-flight across all 5 chunks and
      // listeners so any redundant invalidation would queue one more read behind it.
      return new Promise<ReturnType<typeof ok<string>>>((resolve) => {
        resolveSseRefresh = resolve
      })
    }
    await resourceCache.fetch('keepers:multi-chunk', loader, {
      ttlMs: 60_000,
      topics: ['keeper_turn'],
    })
    expect(fetchCount).toBe(1)

    const invalidateSpy = vi.spyOn(resourceCache, 'invalidateTopics')
    const cacheSig = resourceCache.observe<string>('keepers:multi-chunk')
    let effectRuns = 0
    const disposeEffect = effect(() => {
      void observerLastEventId.value
      void cacheSig.value
      effectRuns += 1
    })
    let initialEffectRuns = effectRuns

    const received: ObserverFrame[] = []
    const unsub = subscribeObserverFrames((frame) => {
      received.push(frame)
      if (extractObserverTopics(frame).includes('keeper_turn')) {
        void resourceCache.fetch('keepers:multi-chunk', loader, {
          ttlMs: 60_000,
          topics: ['keeper_turn'],
          reason: 'sse',
        })
      }
    })

    const streamPromise = startObserverStream({
      fetchImpl: async () => new Response(stream, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })

    try {
      await flushMicrotasks()
      // The fresh handshake marks the entry read before the stream stale; count
      // only what the chunks cause.
      initialEffectRuns = effectRuns

      // Feed 5 separate Uint8Array SSE chunks within the same animation frame.
      for (let seq = 1; seq <= 5; seq += 1) {
        streamCtrl.enqueue(
          encoder.encode(
            `id: ${seq}\nevent: keeper_turn_changed\ndata: {"type":"keeper_turn_changed","seq":${seq}}\n\n`,
          ),
        )
        await flushMicrotasks(4)
      }

      // Nothing flushed before the frame tick; only ONE rAF was scheduled across all 5 chunks.
      expect(raf.rafSpy).toHaveBeenCalledTimes(1)
      expect(invalidateSpy).toHaveBeenCalledTimes(0)
      expect(received).toHaveLength(0)

      // Next animation frame flushes all 5 chunks in one coalesced burst.
      raf.runAllFrames(16)
      await flushMicrotasks()

      expect(invalidateSpy).toHaveBeenCalledTimes(1)
      expect(received.map((f) => f.id)).toEqual(['1', '2', '3', '4', '5'])
      expect(observerLastEventId.value).toBe('5')
      expect(fetchCount).toBe(2)
      expect(abortedCount).toBe(0)
      expect(resolveSseRefresh).not.toBeNull()

      resolveSseRefresh!(ok('snap-2'))
      await flushMicrotasks()
      expect(cacheSig.value.kind === 'value' && cacheSig.value.data).toBe('snap-2')
      // No read was queued behind the refresh.
      expect(fetchCount).toBe(2)
      // 1 batched flush + at most 1 async loader settlement (not 5+ separate renders).
      expect(effectRuns - initialEffectRuns).toBeLessThanOrEqual(2)
    } finally {
      unsub()
      disposeEffect()
      stopObserverStream()
      try { streamCtrl.close() } catch { /* already closed */ }
      await streamPromise
      raf.restore()
    }
  })

  it('marks what a closed screen read stale when the stream comes back after a gap', async () => {
    // A first stream leaves a position to resume from.
    await startObserverStream({
      fetchImpl: async () => new Response('id: 10\nevent: message\ndata: {"type":"board_changed"}\n\n', { headers: observerHeaders }),
      autoReconnect: false,
    })
    // Read after the drop, by a screen that is closed again.
    const load = vi.fn(async () => ok('ledger'))
    await resourceCache.fetch('schedule-page', load, { topics: ['schedules'], reason: 'mount' })
    expect(resourceCache.peek('schedule-page')).toMatchObject({ kind: 'value', stale: false })
    const running = startObserverStream({
      fetchImpl: async () => new Response(new ReadableStream<Uint8Array>(), {
        headers: { ...observerHeaders, 'x-masc-sse-replay': 'resumed-after-gap', 'x-masc-sse-replay-missed-through': '12' },
      }),
      autoReconnect: false,
    })
    try {
      await flushMicrotasks()
      // The handshake says the stream may be behind: the next open reads again.
      expect(resourceCache.peek('schedule-page')).toMatchObject({ kind: 'value', stale: true })
      await resourceCache.fetch('schedule-page', load, { topics: ['schedules'], reason: 'mount' })
      expect(load).toHaveBeenCalledTimes(2)
    } finally {
      stopObserverStream()
      await running
    }
  })

  it('keeps the state the handshake set when the gap frame it announced arrives after a view read', async () => {
    const raf = installManualRaf()
    // A first stream leaves a position to resume from.
    await startObserverStream({
      fetchImpl: async () => new Response('id: 10\nevent: message\ndata: {"type":"board_changed"}\n\n', { headers: observerHeaders }),
      autoReconnect: false,
    })
    const reasons: string[] = []
    const stopResync = subscribeObserverResync((reason) => reasons.push(reason))
    const stopReconnect = subscribeObserverReconnect(() => {})
    let events!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({ start(controller) { events = controller } })
    const running = startObserverStream({
      fetchImpl: async () => new Response(stream, {
        headers: { ...observerHeaders, 'x-masc-sse-replay': 'resumed-after-gap', 'x-masc-sse-replay-missed-through': '12' },
      }),
      autoReconnect: false,
    })
    try {
      await flushMicrotasks()
      expect(viewProvenance.value).toBe('SYNCED')
      events.enqueue(new TextEncoder().encode(
        'event: observer_resync_required\ndata: {"type":"observer_resync_required","reason":"replay_gap"}\n\n'))
      await flushMicrotasks()
      // The read the handshake started lands before the frame is handed out.
      markViewSynced()
      raf.runAllFrames()
      expect(reasons).toEqual(['observer_resync_required'])
      expect(viewProvenance.value).toBe('LIVE SSE')
    } finally {
      stopResync()
      stopReconnect()
      stopObserverStream()
      await running
      raf.restore()
    }
  })

  it('preserves cursor ordering across interleaved cursor-only heartbeats and cursor resets within a burst', async () => {
    const raf = installManualRaf()
    const encoder = new TextEncoder()
    let streamCtrl!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        streamCtrl = controller
      },
    })
    const invalidateSpy = vi.spyOn(resourceCache, 'invalidateTopics')

    const streamPromise = startObserverStream({
      fetchImpl: async () => new Response(stream, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })

    try {
      await flushMicrotasks()

      // Frame id=10 -> cursor-only id=11 -> Frame id=12 in one frame:
      // cursor 11 must not overwrite 12 or split topic invalidation.
      streamCtrl.enqueue(encoder.encode('id: 10\nevent: keeper_turn_changed\ndata: {"type":"keeper_turn_changed"}\n\n'))
      await flushMicrotasks(4)
      streamCtrl.enqueue(encoder.encode('id: 11\n\n'))
      await flushMicrotasks(4)
      streamCtrl.enqueue(encoder.encode('id: 12\nevent: keeper_turn_changed\ndata: {"type":"keeper_turn_changed"}\n\n'))
      await flushMicrotasks(4)

      raf.runAllFrames(16)
      expect(invalidateSpy).toHaveBeenCalledTimes(1)
      expect(observerLastEventId.value).toBe('12')

      // Frame id=13 followed by empty cursor reset (`id:\n\n`) resets lastEventId to null.
      streamCtrl.enqueue(encoder.encode('id: 13\nevent: board_changed\ndata: {"type":"board_changed"}\n\n'))
      await flushMicrotasks(4)
      streamCtrl.enqueue(encoder.encode('id:\n\n'))
      await flushMicrotasks(4)

      raf.runAllFrames(32)
      expect(invalidateSpy).toHaveBeenCalledTimes(2)
      expect(observerLastEventId.value).toBeNull()
    } finally {
      stopObserverStream()
      try { streamCtrl.close() } catch { /* already closed */ }
      await streamPromise
      raf.restore()
    }
  })

  it('synchronously flushes buffered frames and trailing cursor on clean EOF and cancels pending rAF', async () => {
    const raf = installManualRaf()
    const encoder = new TextEncoder()
    let streamCtrl!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        streamCtrl = controller
      },
    })

    const received: string[] = []
    const unsub = subscribeObserverFrames((frame) => {
      received.push(frame.id ?? 'none')
    })
    const invalidateSpy = vi.spyOn(resourceCache, 'invalidateTopics')

    const streamPromise = startObserverStream({
      fetchImpl: async () => new Response(stream, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })

    try {
      await flushMicrotasks()

      streamCtrl.enqueue(encoder.encode('id: 40\nevent: board_changed\ndata: {"type":"board_changed"}\n\n'))
      await flushMicrotasks(4)
      streamCtrl.enqueue(encoder.encode('id: 41\nevent: board_changed\ndata: {"type":"board_changed"}\n\n'))
      await flushMicrotasks(4)
      streamCtrl.enqueue(encoder.encode('id: 42\n\n'))
      await flushMicrotasks(4)

      // rAF has NOT fired yet, so buffered frames are still pending.
      expect(received).toEqual([])
      expect(raf.callbacks.size).toBe(1)

      // Clean EOF must synchronously flush frames + cursor and cancel the pending rAF.
      streamCtrl.close()
      await streamPromise

      expect(received).toEqual(['40', '41'])
      expect(invalidateSpy).toHaveBeenCalledTimes(1)
      expect(observerLastEventId.value).toBe('42')
      expect(raf.cafSpy).toHaveBeenCalledTimes(1)
      expect(raf.callbacks.size).toBe(0)
      expect(viewProvenance.value).toBe('STREAM_GAP')
    } finally {
      unsub()
      raf.restore()
    }
  })

  it('cancels pending frame flush and discards buffered frames on stopObserverStream() and bumpSessionEpoch()', async () => {
    const raf = installManualRaf()
    const encoder = new TextEncoder()

    // 1. Explicit stopObserverStream() before rAF fires discards buffered frames.
    let ctrl1!: ReadableStreamDefaultController<Uint8Array>
    const stream1 = new ReadableStream<Uint8Array>({
      start(controller) {
        ctrl1 = controller
      },
    })
    const received1: ObserverFrame[] = []
    const unsub1 = subscribeObserverFrames((f) => received1.push(f))
    const invalidateSpy = vi.spyOn(resourceCache, 'invalidateTopics')

    const p1 = startObserverStream({
      fetchImpl: async () => new Response(stream1, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })

    try {
      await flushMicrotasks()
      ctrl1.enqueue(encoder.encode('id: 101\nevent: keeper_turn_changed\ndata: {"type":"keeper_turn_changed"}\n\n'))
      await flushMicrotasks(4)

      const capturedCb = Array.from(raf.callbacks.values())[0]!
      expect(capturedCb).toBeTypeOf('function')

      stopObserverStream()
      await p1

      expect(raf.cafSpy).toHaveBeenCalledTimes(1)
      // Even if a stale rAF callback fires late, the flush token blocks it.
      capturedCb(16)
      expect(received1).toHaveLength(0)
      expect(invalidateSpy).toHaveBeenCalledTimes(0)
      expect(observerLastEventId.value).toBeNull()
    } finally {
      unsub1()
      try { ctrl1.close() } catch { /* already closed */ }
    }

    // 2. Epoch advance via bumpSessionEpoch() cancels pending rAF and leaks zero stale frames.
    let ctrl2!: ReadableStreamDefaultController<Uint8Array>
    const stream2 = new ReadableStream<Uint8Array>({
      start(controller) {
        ctrl2 = controller
      },
    })
    const received2: ObserverFrame[] = []
    const unsub2 = subscribeObserverFrames((f) => received2.push(f))

    const p2 = startObserverStream({
      fetchImpl: async () => new Response(stream2, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })

    try {
      await flushMicrotasks()
      ctrl2.enqueue(encoder.encode('id: 202\nevent: board_changed\ndata: {"type":"board_changed"}\n\n'))
      await flushMicrotasks(4)

      const capturedCb2 = Array.from(raf.callbacks.values())[0]!
      expect(observerConnected.value).toBe(true)
      bumpSessionEpoch()
      await p2
      // Nothing started a stream for the new session, so the top bar must not
      // keep showing the ended one as connected.
      expect(observerConnected.value).toBe(false)

      capturedCb2(32)
      expect(received2).toHaveLength(0)
      expect(invalidateSpy).toHaveBeenCalledTimes(0)
      expect(observerLastEventId.value).toBeNull()
      expect(viewProvenance.value).toBe('SNAPSHOT')
    } finally {
      unsub2()
      try { ctrl2.close() } catch { /* already closed */ }
    }

    // 3. Hidden tab (queueMicrotask branch): stopObserverStream() blocks a late microtask flush.
    setVisibility('hidden')
    let ctrl3!: ReadableStreamDefaultController<Uint8Array>
    const stream3 = new ReadableStream<Uint8Array>({
      start(controller) {
        ctrl3 = controller
      },
    })
    const received3: ObserverFrame[] = []
    const unsub3 = subscribeObserverFrames((f) => received3.push(f))
    const rafCallsBeforeHidden = raf.rafSpy.mock.calls.length
    const microtaskCallbacks: Array<() => void> = []

    const p3 = startObserverStream({
      fetchImpl: async () => new Response(stream3, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })

    try {
      await flushMicrotasks()
      const qmSpy = vi.spyOn(globalThis, 'queueMicrotask').mockImplementation((cb: VoidFunction) => {
        microtaskCallbacks.push(cb)
      })
      try {
        ctrl3.enqueue(encoder.encode('id: 303\nevent: keeper_turn_changed\ndata: {"type":"keeper_turn_changed"}\n\n'))
        await flushMicrotasks(4)
      } finally {
        qmSpy.mockRestore()
      }

      expect(raf.rafSpy).toHaveBeenCalledTimes(rafCallsBeforeHidden)
      expect(microtaskCallbacks).toHaveLength(1)
      expect(received3).toHaveLength(0)

      stopObserverStream()
      await p3

      // Even when the queued microtask fires after stop, the flush token blocks it.
      microtaskCallbacks[0]!()
      expect(received3).toHaveLength(0)
      expect(invalidateSpy).toHaveBeenCalledTimes(0)
      expect(observerLastEventId.value).toBeNull()
    } finally {
      unsub3()
      try { ctrl3.close() } catch { /* already closed */ }
      raf.restore()
    }
  })

  it('falls back to queueMicrotask when document is hidden', async () => {
    setVisibility('hidden')
    const raf = installManualRaf()
    const encoder = new TextEncoder()

    // Hidden tab flushes without scheduling requestAnimationFrame.
    let ctrl1!: ReadableStreamDefaultController<Uint8Array>
    const stream1 = new ReadableStream<Uint8Array>({
      start(controller) {
        ctrl1 = controller
      },
    })
    const received: string[] = []
    const unsub = subscribeObserverFrames((f) => received.push(f.id ?? 'none'))

    const p1 = startObserverStream({
      fetchImpl: async () => new Response(stream1, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })

    try {
      await flushMicrotasks()
      ctrl1.enqueue(encoder.encode('id: 301\nevent: board_changed\ndata: {"type":"board_changed"}\n\n'))
      await flushMicrotasks()

      expect(raf.rafSpy).not.toHaveBeenCalled()
      expect(received).toEqual(['301'])
      expect(observerLastEventId.value).toBe('301')
    } finally {
      unsub()
      stopObserverStream()
      try { ctrl1.close() } catch { /* already closed */ }
      await p1
      raf.restore()
    }
  })

  it('cancels a pending rAF and falls back to microtask if tab hides mid-burst', async () => {
    const raf = installManualRaf()
    const encoder = new TextEncoder()
    let ctrl!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        ctrl = controller
      },
    })
    const received: string[] = []
    const unsub = subscribeObserverFrames((f) => received.push(f.id ?? 'none'))
    const invalidateSpy = vi.spyOn(resourceCache, 'invalidateTopics')

    const p = startObserverStream({
      fetchImpl: async () => new Response(stream, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })

    try {
      await flushMicrotasks()
      // Chunk 1 arrives while visible -> schedules rAF.
      ctrl.enqueue(encoder.encode('id: 401\nevent: keeper_turn_changed\ndata: {"type":"keeper_turn_changed"}\n\n'))
      await flushMicrotasks(4)
      expect(raf.rafSpy).toHaveBeenCalledTimes(1)
      expect(received).toEqual([])

      // Tab transitions to hidden, then Chunk 2 arrives -> cancels paused rAF and flushes both via microtask.
      setVisibility('hidden')
      ctrl.enqueue(encoder.encode('id: 402\nevent: keeper_turn_changed\ndata: {"type":"keeper_turn_changed"}\n\n'))
      await flushMicrotasks()

      expect(raf.cafSpy).toHaveBeenCalledTimes(1)
      expect(received).toEqual(['401', '402'])
      expect(invalidateSpy).toHaveBeenCalledTimes(1)
      expect(observerLastEventId.value).toBe('402')
    } finally {
      unsub()
      stopObserverStream()
      try { ctrl.close() } catch { /* already closed */ }
      await p
      raf.restore()
    }
  })

  it('flushes a pending rAF immediately on visibilitychange to hidden even with no subsequent chunk', async () => {
    const raf = installManualRaf()
    const encoder = new TextEncoder()
    let ctrl!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        ctrl = controller
      },
    })
    const received: string[] = []
    const unsub = subscribeObserverFrames((f) => received.push(f.id ?? 'none'))
    const invalidateSpy = vi.spyOn(resourceCache, 'invalidateTopics')

    const p = startObserverStream({
      fetchImpl: async () => new Response(stream, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })

    try {
      await flushMicrotasks()
      // Single final chunk arrives while visible -> schedules rAF, no Chunk 2 ever arrives.
      ctrl.enqueue(encoder.encode('id: 501\nevent: approval:pending\ndata: {"type":"approval:pending"}\n\n'))
      await flushMicrotasks(4)
      expect(raf.rafSpy).toHaveBeenCalledTimes(1)
      expect(received).toEqual([])
      expect(observerLastEventId.value).toBeNull()

      // User switches tabs before rAF fires -> visibilitychange cancels paused rAF and flushes via microtask.
      setVisibility('hidden')
      document.dispatchEvent(new Event('visibilitychange'))
      await flushMicrotasks()

      expect(raf.cafSpy).toHaveBeenCalledTimes(1)
      expect(raf.callbacks.size).toBe(0)
      expect(received).toEqual(['501'])
      expect(invalidateSpy).toHaveBeenCalledTimes(1)
      expect(observerLastEventId.value).toBe('501')
    } finally {
      unsub()
      stopObserverStream()
      try { ctrl.close() } catch { /* already closed */ }
      await p
      raf.restore()
    }
  })
})

describe('core/observer Lane Add-on dataset invalidation (#56892)', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    setMemberSession()
  })

  afterEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
  })

  it('ends the session when the stream is refused because its login has ended', async () => {
    setMemberSession()
    await startObserverStream({
      autoReconnect: false,
      fetchImpl: async () => Response.json({ error: 'the route needs a credential' }, { status: 401 }),
    })
    await vi.waitFor(() => expect(authSession.value.kind).toBe('signed_out'))
  })

  it.each([true, false])('only closes the workspace when whoami confirms a stream denial (%s)', async denied => {
    const session = makeSignedInSession()
    authSession.value = session
    const epoch = sessionEpoch.peek()
    const calls: string[] = []
    await startObserverStream({
      autoReconnect: false,
      fetchImpl: async input => {
        calls.push(String(input))
        if (String(input) === '/api/v1/auth/whoami' && !denied) {
          return Response.json({ principal: { kind: 'human', id: session.accountId }, role: session.role })
        }
        return new Response(null, { status: 403 })
      },
    })
    await flushMicrotasks()
    expect(calls).toEqual(['/api/v1/auth/events', '/api/v1/auth/whoami'])
    expect(authSession.peek().kind).toBe(denied ? 'access_denied' : 'signed_in')
    expect(sessionEpoch.peek()).toBe(epoch + Number(denied))
  })

  it('refetches a fresh lane_addon entry after the server announces lane_addons', async () => {
    const loader = vi.fn(async () => ok({ seq: loader.mock.calls.length }))
    const read = () => resourceCache.fetch('lane-addon-observe-test', loader, {
      ttlMs: 15_000,
      topics: ['lane_addon'],
      reason: 'sse',
    })
    await read()
    await read()
    expect(loader).toHaveBeenCalledTimes(1)

    const frame: ObserverFrame = {
      id: null,
      event: 'message',
      data: { type: 'dataset_invalidation', dataset: 'lane_addons', instance_id: 'instance-1' },
      raw: '',
    }
    resourceCache.invalidateTopics(extractObserverTopics(frame))
    await read()
    expect(loader).toHaveBeenCalledTimes(2)
  })
})

describe('core/observer first stream after sign-in', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resourceCache.clearAll()
    setVisibility('visible')
  })

  afterEach(() => {
    resetObserverStateForTests()
    resetAuthStateForTests()
    resourceCache.clearAll()
    vi.restoreAllMocks()
  })

  it('continues from the position the sign-in answer carried and keeps what views read after it', async () => {
    const json = (body: unknown, headers: Record<string, string> = {}) =>
      new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json', ...headers } })
    const signIn = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return json({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return json({ user_id: 'usr-boot', csrf_token: 'csrf-boot' })
      if (url === '/api/v1/auth/whoami') {
        return json(
          { principal: { kind: 'human', id: 'usr-boot' }, role: 'admin' },
          { 'x-masc-sse-instance-id': 'boot-observer', 'last-event-id': '41' },
        )
      }
      throw new Error(`unexpected url: ${url}`)
    })
    expect(await bootstrapAuthSession({ fetchImpl: signIn as unknown as typeof fetch }))
      .toMatchObject({ kind: 'signed_in' })
    // A view reads once the session is committed, before the stream answers.
    const load = vi.fn(async () => ok('read'))
    await resourceCache.fetch('boot-read', load, { topics: ['schedules'], reason: 'mount' })
    const invalidateAll = vi.spyOn(resourceCache, 'invalidateAll')
    const sent: Record<string, string>[] = []
    const stream = new ReadableStream<Uint8Array>({ start() {} })
    const running = startObserverStream({
      fetchImpl: async (_input, init) => {
        sent.push({ ...(init?.headers as Record<string, string>) })
        return new Response(stream, {
          headers: { ...observerHeaders, 'x-masc-sse-instance-id': 'boot-observer', 'x-masc-sse-replay': 'resumed' },
        })
      },
      autoReconnect: false,
    })
    try {
      await flushMicrotasks()
      expect(sent).toEqual([
        expect.objectContaining({ 'x-masc-sse-instance-id': 'boot-observer', 'last-event-id': '41' }),
      ])
      expect(invalidateAll).not.toHaveBeenCalled()
      expect(load).toHaveBeenCalledTimes(1)
      expect(viewProvenance.value).toBe('LIVE SSE')
    } finally {
      stopObserverStream()
      await running
    }
  })
})

describe('core/observer session change while a stream is live', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resourceCache.clearAll()
    setVisibility('visible')
  })

  afterEach(() => {
    resetObserverStateForTests()
    resetAuthStateForTests()
    resourceCache.clearAll()
    vi.restoreAllMocks()
  })

  it.each([
    { change: 'role', role: 'worker', workspace: 'default' },
    { change: 'workspace', role: 'admin', workspace: 'ws-next' },
  ] as const)('resumes the app stream when the $change changes', async ({ role, workspace }) => {
    const json = (body: unknown, headers: Record<string, string> = {}) =>
      new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json', ...headers } })
    const signInAs = (role: 'admin' | 'worker', eventId: string, workspaceId?: string) => (async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/health') return json({ account_mode: 'Multi_account' })
      if (url === '/auth/session') return json({ user_id: 'usr-switch', csrf_token: 'csrf-switch' })
      if (url === '/api/v1/auth/whoami') {
        return json(
          { principal: { kind: 'human', id: 'usr-switch' }, role, workspace_id: workspaceId },
          { 'x-masc-sse-instance-id': 'switch-observer', 'last-event-id': eventId },
        )
      }
      throw new Error(`unexpected url: ${url}`)
    }) as unknown as typeof fetch
    const opened: { readonly headers: Record<string, string>; readonly signal: AbortSignal }[] = []
    const invalidateAll = vi.spyOn(resourceCache, 'invalidateAll')
    const streamFetch = (async (_input: RequestInfo | URL, init?: RequestInit) => {
      opened.push({ headers: { ...(init?.headers as Record<string, string>) }, signal: init?.signal as AbortSignal })
      const replay = opened.at(-1)!.headers['last-event-id'] ? 'resumed' : 'fresh'
      return new Response(new ReadableStream<Uint8Array>({ start() {} }), {
        headers: { ...observerHeaders, 'x-masc-sse-instance-id': 'switch-observer', 'x-masc-sse-replay': replay },
      })
    }) as unknown as typeof fetch
    const running: Promise<void>[] = []
    // As the app does (app.ts): it subscribes before any stream starts, and
    // starts the stream again when the epoch moves.
    let lastEpoch = sessionEpoch.peek()
    const unsubscribe = sessionEpoch.subscribe((epoch) => {
      if (epoch === lastEpoch) return
      lastEpoch = epoch
      if (canAccessMemberWorkspace(authSession.peek())) {
        running.push(startObserverStream({ fetchImpl: streamFetch, autoReconnect: false }))
      }
    })
    try {
      expect(await bootstrapAuthSession({ fetchImpl: signInAs('admin', '41') })).toMatchObject({ kind: 'signed_in' })
      lastEpoch = sessionEpoch.peek()
      running.push(startObserverStream({ fetchImpl: streamFetch, autoReconnect: false }))
      await flushMicrotasks()
      expect(observerConnected.value).toBe(true)

      // The new epoch starts its stream inside the app's subscriber.
      expect(await bootstrapAuthSession({ fetchImpl: signInAs(role, '57', workspace) }))
        .toMatchObject({ kind: 'signed_in', role, workspaceId: workspace })
      await flushMicrotasks()

      expect(opened).toHaveLength(2)
      expect(opened[0]!.signal.aborted).toBe(true)
      expect(opened[1]!.signal.aborted).toBe(false)
      expect(opened[1]!.headers).toMatchObject({ 'x-masc-sse-instance-id': 'switch-observer', 'last-event-id': '57' })
      expect(observerConnected.value).toBe(true)
      expect(invalidateAll).not.toHaveBeenCalled()
    } finally {
      unsubscribe()
      stopObserverStream()
      await Promise.all(running)
    }
  })
})
