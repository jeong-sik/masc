import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { effect } from '@preact/signals-react'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { err, ok, type Result } from '../lib/result'
import { bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from './auth'
import type { ApiError } from './transport'
import {
  ResourceCache,
  formatObserved,
  observedAbsent,
  observedFailed,
  observedLoading,
  observedUnreported,
  observedValue,
} from './resource-cache'

describe('core/resource-cache & Observed<T>', () => {
  let nowMs = 1_000_000
  let cache: ResourceCache

  beforeEach(() => {
    resetAuthStateForTests()
    nowMs = 1_000_000
    cache = new ResourceCache(() => nowMs)
  })

  afterEach(() => {
    cache.dispose()
    resetAuthStateForTests()
  })

  it('keeps an addition readable but a revocation in either order wins until a new answer', async () => {
    const key = 'reader'
    const topics = ['entries', 'rights']
    const read = () => cache.fetch<string>(key, async () => ok('shown'), { topics })
    const approved = () => {
      const state = cache.peek<string>(key)
      return state?.kind === 'value' && (!state.stale || !!state.onlyAdditions)
    }
    await read()
    cache.invalidateTopics(['entries', 'entries'], 'entries')
    expect(cache.peek(key)).toMatchObject({ kind: 'value', stale: true, onlyAdditions: true })
    cache.invalidateTopic('rights')
    expect(approved()).toBe(false)
    cache.invalidateTopics(['entries'], 'entries')
    expect(approved()).toBe(false)
    for (const mixed of [['rights', 'entries'], ['entries', 'rights']]) {
      await read()
      cache.invalidateTopics(mixed, 'entries')
      expect(approved()).toBe(false)
    }
    await read()
    cache.invalidateTopics(['entries'], 'entries')
    expect(approved()).toBe(true)
    cache.invalidateAll()
    expect(approved()).toBe(false)
  })

  it('can display a late initial read after additions but never across a recheck or denial', async () => {
    const key = 'journal'
    const topics = ['entries']
    let finish!: (result: Result<string, ApiError>) => void
    const start = () => cache.fetch<string>(key, () => new Promise(resolve => { finish = resolve }),
      { topics, retainOnRetryableError: true })
    const insert = () => cache.invalidateTopics(topics, 'entries')
    const initial = start()
    insert()
    finish(ok('first'))
    await initial
    expect(cache.peek(key)).toMatchObject({ kind: 'value', data: 'first', stale: true, onlyAdditions: true })
    const lagging = start()
    insert()
    cache.invalidateKey(key)
    insert()
    finish(ok('late'))
    await lagging
    const hidden = cache.peek<string>(key)
    expect(hidden).toMatchObject({ kind: 'value', stale: true })
    expect(hidden?.kind === 'value' && hidden.onlyAdditions).toBeFalsy()
    const allowed = start()
    finish(ok('now'))
    await allowed
    insert()
    const transient = start()
    finish(err({ kind: 'network', code: null, message: 'offline', retryable: true, status: null }))
    await transient
    expect(cache.peek(key)).toMatchObject({ kind: 'value', data: 'now', onlyAdditions: true,
      refreshError: { kind: 'network' } })
    const denied = start()
    insert()
    finish(err({ kind: 'forbidden', code: null, message: 'denied', retryable: false, status: 403 }))
    await denied
    insert()
    expect(cache.peek(key)).toMatchObject({ kind: 'failed', retryable: false })
  })

  it('orders checked frames and reads by the source observation and leaves a queued refresh intact', async () => {
    const epoch = currentSessionEpoch()
    const observedAt = (value: number) => value
    const key = 'measurements'
    let finish!: (result: Result<number, ApiError>) => void
    const initial = cache.fetch<number>(key, () => new Promise(resolve => { finish = resolve }), { observedAt })
    expect(cache.acceptFrame(key, epoch, 20, observedAt)).toBe(true)
    expect(cache.acceptFrame(key, epoch, 10, observedAt)).toBe(false)
    expect(cache.acceptFrame(key, epoch, NaN, observedAt)).toBe(false)
    finish(ok(12))
    expect(await initial).toEqual(observedValue(20, nowMs))

    const next = cache.fetch<number>(key, () => new Promise(resolve => { finish = resolve }), {
      observedAt, reason: 'manual',
    })
    cache.invalidateKey(key)
    const follow = vi.fn(async () => ok(40))
    const pending = cache.fetch(key, follow, { observedAt, reason: 'sse' })
    expect(cache.acceptFrame(key, epoch, 30, observedAt)).toBe(true)
    expect(cache.peek(key)).toEqual(observedValue(30, nowMs, true))
    finish(ok(25))
    await next
    expect(await pending).toEqual(observedValue(40, nowMs))
    expect(follow).toHaveBeenCalledTimes(1)
    expect(cache.acceptFrame(key, epoch, 35, observedAt)).toBe(false)
    expect(cache.observeKeepingLastValue(key).peek()).toEqual(observedValue(40, nowMs))
  })

  it('uses frame order for failures and absence and source time for comparable values', async () => {
    const epoch = currentSessionEpoch()
    const observedAt = (value: number) => value
    const key = 'readings'
    const malformed: ApiError = { kind: 'decode', status: 200, code: null, message: 'invalid', retryable: false }
    const missing: ApiError = { ...malformed, kind: 'not_found', status: 404 }
    const denied: ApiError = { ...malformed, kind: 'forbidden', status: 403 }
    const read = (answer: Result<number | null, ApiError>, frame: number) => {
      const pending = cache.fetch<number>(key, async () => answer, { reason: 'manual', observedAt })
      expect(cache.acceptFrame(key, epoch, frame, observedAt)).toBe(true)
      return pending
    }
    expect(await read(err(malformed), 10)).toEqual(observedValue(10, nowMs))
    expect(cache.observeKeepingLastValue(key).peek()).toEqual(observedValue(10, nowMs))
    expect(await read(ok(null), 20)).toEqual(observedValue(20, nowMs))
    expect(await read(err(missing), 30)).toEqual(observedValue(30, nowMs))
    expect(await read(ok(50), 40)).toEqual(observedValue(50, nowMs))
    const rejected = cache.fetch<number>(key, async () => err(malformed), { reason: 'manual', observedAt })
    expect(cache.acceptFrame(key, epoch, 49, observedAt)).toBe(false)
    expect(await rejected).toEqual(observedFailed(malformed))
    expect(await read(err(denied), 60)).toEqual(observedFailed(denied))
  })

  it.each([401, 403])('a stream %i revokes older reads and retained data until a fresh read', async status => {
    const epoch = currentSessionEpoch()
    const key = 'shared'
    const denied: ApiError = { kind: status === 401 ? 'unauthorized' : 'forbidden', status,
      code: null, message: 'denied', retryable: false }
    const observedAt = (n: number) => n
    const load = (value: number) => cache.fetch(key, async () => ok(value), { observedAt })
    const pending = load(50)
    expect(cache.acceptFrame(key, epoch, 10, observedAt)).toBe(true)
    cache.rejectFrame(key, epoch, { ...denied, kind: 'network', status: 503 })
    expect(cache.peek(key)).toEqual(observedValue(10, nowMs))
    cache.rejectFrame(key, epoch, denied)
    expect(cache.observeKeepingLastValue(key).peek()).toEqual(observedFailed(denied))
    expect(cache.acceptFrame(key, epoch, 20, observedAt)).toBe(false)
    expect(await pending).toEqual(observedFailed(denied))
    expect(cache.acceptFrame(key, epoch, 30, observedAt)).toBe(false)
    expect(await load(40)).toEqual(observedValue(40, nowMs))
    expect(cache.acceptFrame(key, epoch, 45, observedAt)).toBe(true)
    bumpSessionEpoch()
    await load(1)
    cache.rejectFrame(key, epoch, denied)
    expect(cache.peek(key)).toEqual(observedValue(1, nowMs))
  })

  it('never reinstates a denied, cleared or prior-session entry from a stream', async () => {
    const epoch = currentSessionEpoch()
    const observedAt = (value: number) => value
    const denied: ApiError = { kind: 'forbidden', status: 403, code: null, message: 'denied', retryable: false }
    await cache.fetch<number>('a', async () => err(denied), { observedAt })
    expect(cache.acceptFrame('a', epoch, 2, observedAt)).toBe(false)
    expect(cache.peek('a')).toEqual(observedFailed(denied))
    cache.clearKey('a')
    expect(cache.acceptFrame('a', epoch, 3, observedAt)).toBe(false)
    expect(cache.peek('a')).toEqual(observedLoading())
    bumpSessionEpoch()
    await cache.fetch('a', async () => ok(1), { observedAt })
    expect(cache.acceptFrame('a', epoch, 4, observedAt)).toBe(false)
    expect(cache.peek('a')).toEqual(observedValue(1, nowMs))
  })

  it('holds a denial across a queued read and rejects older frames after a decode failure', async () => {
    const epoch = currentSessionEpoch()
    const observedAt = (value: number) => value
    const key = 'ordered'
    const frame = (at: number) => cache.acceptFrame(key, epoch, at, observedAt)
    let finish!: (result: Result<number, ApiError>) => void
    const loader = () => new Promise<Result<number, ApiError>>(resolve => { finish = resolve })
    const denied: ApiError = { kind: 'forbidden', status: 403, code: null, message: 'denied', retryable: false }
    const malformed: ApiError = { ...denied, kind: 'decode', status: 200, message: 'invalid' }
    const initial = cache.fetch(key, loader, { observedAt })
    expect(frame(20)).toBe(true)
    cache.invalidateKey(key)
    const next = cache.fetch(key, loader, { reason: 'sse', observedAt })
    finish(err(denied))
    await initial
    expect(frame(25)).toBe(false)
    finish(err(malformed))
    await next
    expect(frame(26)).toBe(false)
    const retry = cache.fetch(key, loader, { observedAt })
    expect(frame(27)).toBe(false)
    finish(ok(30))
    await retry
    expect(frame(31)).toBe(true)
    await cache.fetch(key, async () => err(malformed), { observedAt, reason: 'manual' })
    expect(frame(30)).toBe(false)
    expect(cache.peek(key)).toEqual(observedFailed(malformed))
    expect(frame(32)).toBe(true)
    expect(cache.peek(key)).toEqual(observedValue(32, nowMs))
  })

  it('settles on the denial when the retry is invalidated without a follow-up', async () => {
    const epoch = currentSessionEpoch()
    const denied: ApiError = { kind: 'forbidden', status: 403, code: null, message: 'denied', retryable: false }
    const key = 'denied'
    await cache.fetch<number>(key, async () => err(denied))
    let finish!: (answer: Result<number, ApiError>) => void
    const retry = cache.fetch<number>(key, () => new Promise(resolve => { finish = resolve }))
    cache.invalidateKey(key)
    finish(ok(30))
    expect(await retry).toEqual(observedFailed(denied))
    expect(cache.isFetching(key)).toBe(false)
    expect(cache.acceptFrame(key, epoch, 35)).toBe(false)
  })

  it('keeps untimestamped frames ahead of earlier reads until a later read or denial', async () => {
    const epoch = currentSessionEpoch()
    const key = 'models'
    let finish!: (answer: Result<number, ApiError>) => void
    const out = cache.fetch<number>(key, () => new Promise(resolve => { finish = resolve }))
    expect(cache.acceptFrame(key, epoch, 0)).toBe(true)
    finish(ok(1))
    expect(await out).toEqual(observedValue(0, nowMs))
    let reject!: (cause: unknown) => void
    const broken = cache.fetch<number>(key, () => new Promise((_, fail) => { reject = fail }), { reason: 'manual' })
    expect(cache.acceptFrame(key, epoch, 0)).toBe(true)
    reject(new Error('late loader exception'))
    expect(await broken).toEqual(observedValue(0, nowMs))
    expect(await cache.fetch(key, async () => ok(2), { reason: 'manual' })).toEqual(observedValue(2, nowMs))
    const denied: ApiError = { kind: 'forbidden', status: 403, code: null, message: 'denied', retryable: false }
    const check = cache.fetch<number>(key, () => new Promise(resolve => { finish = resolve }), { reason: 'manual' })
    expect(cache.acceptFrame(key, epoch, 3)).toBe(true)
    finish(err(denied))
    expect(await check).toEqual(observedFailed(denied))
    expect(cache.acceptFrame(key, epoch, 4)).toBe(false)
  })

  it('formats Observed<T> honestly without conflating absent/unreported with zero', () => {
    expect(formatObserved(observedValue(0))).toBe('0')
    expect(formatObserved(observedValue(42), (n) => `${n}ms`)).toBe('42ms')
    expect(formatObserved(observedAbsent())).toBe('없음')
    expect(formatObserved(observedUnreported())).toBe('미보고')
    expect(formatObserved(observedLoading())).toBe('불러오는 중…')
    expect(
      formatObserved(
        observedFailed({
          kind: 'server',
          status: 500,
          code: null,
          message: 'boom',
          retryable: true,
        }),
      ),
    ).toBe('오류')
  })

  it('deduplicates concurrent GETs and blocks refetch storms on route/sse while fresh', async () => {
    let calls = 0
    const loader = vi.fn(async () => {
      calls += 1
      return ok({ total: calls })
    })

    const [a, b, c] = await Promise.all([
      cache.fetch('keepers', loader, { ttlMs: 10_000, topics: ['keeper_updated'], reason: 'mount' }),
      cache.fetch('keepers', loader, { ttlMs: 10_000, topics: ['keeper_updated'], reason: 'route' }),
      cache.fetch('keepers', loader, { ttlMs: 10_000, topics: ['keeper_updated'], reason: 'sse' }),
    ])

    expect(calls).toBe(1)
    expect(a.kind).toBe('value')
    expect(b).toEqual(a)
    expect(c).toEqual(a)

    // Subsequent route/sse reads within TTL MUST NOT refetch
    nowMs += 2_000
    await cache.fetch('keepers', loader, { ttlMs: 10_000, reason: 'route' })
    await cache.fetch('keepers', loader, { ttlMs: 10_000, reason: 'sse' })
    expect(calls).toBe(1)

    // Manual refresh explicitly bypasses fresh TTL
    const manual = await cache.fetch('keepers', loader, { ttlMs: 10_000, reason: 'manual' })
    expect(calls).toBe(2)
    expect(manual.kind === 'value' && manual.data.total).toBe(2)
  })

  it('retries a retained failure within the TTL and drops old data on a forbidden response', async () => {
    const unavailable: ApiError = {
      kind: 'server', status: 503, code: null, message: 'unavailable', retryable: true,
    }
    const forbidden: ApiError = {
      kind: 'forbidden', status: 403, code: null, message: 'forbidden', retryable: false,
    }
    const policy = { retainOnRetryableError: true }
    await cache.fetch('keepers', async () => ok(['keeper']), policy)
    const retained = await cache.fetch('keepers', async () => err(unavailable), {
      ...policy, reason: 'manual',
    })
    expect(retained).toEqual({
      ...observedValue(['keeper'], nowMs, true),
      refreshError: unavailable,
    })
    const recovered = await cache.fetch('keepers', async () => ok(['new-keeper']), {
      ...policy, reason: 'sse',
    })
    expect(recovered).toEqual(observedValue(['new-keeper'], nowMs))
    const rejected = await cache.fetch('keepers', async () => err(forbidden), {
      ...policy, reason: 'manual',
    })
    expect(rejected).toEqual(observedFailed(forbidden))
  })

  it('shows a reader the last value through a failure that may pass, and leaves the entry saying what its read answered', async () => {
    const unavailable: ApiError = { kind: 'server', status: 502, code: null, message: 'HTTP 502', retryable: true }
    const forbidden: ApiError = { kind: 'forbidden', status: 403, code: null, message: 'forbidden', retryable: false }
    let next: Result<string | null, ApiError> = ok('first')
    const read = (reason: 'sse' | 'manual' = 'manual') => cache.fetch<string>('status', async () => next, { ttlMs: 10_000, reason })
    const entry = cache.observe<string>('status')
    const kept = cache.observeKeepingLastValue<string>('status')

    // An entry that never held a value has nothing to keep.
    next = err(unavailable)
    await read()
    expect(kept.value).toEqual(observedFailed(unavailable))

    next = ok('first')
    await read()
    expect(kept.value).toEqual(entry.value)
    expect(kept.value).toMatchObject({ kind: 'value', data: 'first', stale: false })

    // The failure, and the read that retries it while the entry shows `loading`.
    next = err(unavailable)
    await read()
    expect(entry.value).toEqual(observedFailed(unavailable))
    expect(kept.value).toMatchObject({ kind: 'value', data: 'first', stale: true, refreshError: unavailable })
    let release: (result: Result<string | null, ApiError>) => void = () => {}
    const retry = cache.fetch<string>('status', () => new Promise((resolve) => { release = resolve }), { reason: 'sse' })
    expect(entry.value).toEqual(observedLoading())
    expect(kept.value).toMatchObject({ kind: 'value', data: 'first', stale: true, refreshError: unavailable })
    release(ok('second'))
    await retry
    expect(kept.value).toMatchObject({ kind: 'value', data: 'second', stale: false })
    expect(kept.value).not.toHaveProperty('refreshError')

    // A failure that will not pass ends what was kept, and so does the retry after it.
    next = err(forbidden)
    await read()
    expect(kept.value).toEqual(observedFailed(forbidden))
    next = err(unavailable)
    await read()
    expect(kept.value).toEqual(observedFailed(unavailable))

    // An absent answer ends it too.
    next = ok('third')
    await read()
    next = ok(null)
    await read()
    next = err(unavailable)
    await read()
    expect(kept.value).toEqual(observedFailed(unavailable))

    // So does an answer that the resource is not there.
    next = ok('third again')
    await read()
    next = err({ kind: 'not_found', status: 404, code: null, message: 'gone', retryable: false })
    await read()
    expect(kept.value).toEqual(observedAbsent('gone'))
    next = err(unavailable)
    await read()
    expect(kept.value).toEqual(observedFailed(unavailable))

    // A read that keeps the value in the entry (`retainOnRetryableError`) shows the same through the view,
    // and a later read without it falls back on the last value a read answered.
    next = ok('held')
    await read()
    next = err(unavailable)
    await cache.fetch<string>('status', async () => next, { ttlMs: 10_000, reason: 'manual', retainOnRetryableError: true })
    expect(entry.value).toMatchObject({ kind: 'value', data: 'held', stale: true, refreshError: unavailable })
    expect(kept.value).toEqual(entry.value)
    await read()
    expect(entry.value).toEqual(observedFailed(unavailable))
    expect(kept.value).toMatchObject({ kind: 'value', data: 'held', stale: true, refreshError: unavailable })

    // A cleared entry keeps nothing, also while a retry is out.
    next = ok('fourth')
    await read()
    next = err(unavailable)
    await read()
    const pending = cache.fetch<string>('status', () => new Promise(() => {}), { reason: 'sse' })
    void pending
    expect(kept.value).toMatchObject({ kind: 'value', data: 'fourth', refreshError: unavailable })
    bumpSessionEpoch()
    expect(entry.value).toEqual(observedLoading())
    expect(kept.value).toEqual(observedLoading())
  })

  it('starts a manual read over instead of joining the read in flight, and drops the answer of the one it replaced', async () => {
    const signals: AbortSignal[] = []
    const answers: Array<(total: number) => void> = []
    const loader = vi.fn((signal: AbortSignal) => {
      signals.push(signal)
      return new Promise<Result<{ total: number } | null, ApiError>>((resolve) => {
        answers.push((total) => resolve(ok({ total })))
      })
    })

    // The first read never answers on its own.
    const first = cache.fetch('keepers', loader, { reason: 'mount' })
    const second = cache.fetch('keepers', loader, { reason: 'manual' })
    expect(loader).toHaveBeenCalledTimes(2)
    expect(signals[0]?.aborted).toBe(true)
    expect(signals[1]?.aborted).toBe(false)

    answers[1]?.(2)
    const fresh = await second
    expect(fresh.kind === 'value' && fresh.data.total).toBe(2)

    // The replaced request answers late: the newer value stays.
    answers[0]?.(1)
    const late = await first
    expect(late.kind === 'value' && late.data.total).toBe(2)
    const kept = cache.peek<{ total: number }>('keepers')
    expect(kept?.kind === 'value' && kept.data.total).toBe(2)
  })

  it('answers a replaced manual read with what it left behind, and a mount read joins the read that replaced it', async () => {
    const answers: Array<(total: number) => void> = []
    const loader = vi.fn(() => new Promise<Result<{ total: number } | null, ApiError>>((resolve) => {
      answers.push((total) => resolve(ok({ total })))
    }))

    // Nothing read yet: the replaced read answers loading.
    const replaced = cache.fetch('keepers', loader, { reason: 'manual' })
    const current = cache.fetch('keepers', loader, { reason: 'manual' })
    answers[0]?.(1)
    expect((await replaced).kind).toBe('loading')
    const joined = cache.fetch('keepers', loader, { reason: 'mount' })
    expect(loader).toHaveBeenCalledTimes(2)
    answers[1]?.(2)
    const first = await joined
    expect(first.kind === 'value' && first.data.total).toBe(2)
    expect(await current).toEqual(first)

    // A list read before: the replaced read answers that list, marked stale.
    const replacedAgain = cache.fetch('keepers', loader, { reason: 'manual' })
    const currentAgain = cache.fetch('keepers', loader, { reason: 'manual' })
    answers[2]?.(3)
    const left = await replacedAgain
    expect(left.kind === 'value' && left.stale && left.data.total).toBe(2)
    const joinedAgain = cache.fetch('keepers', loader, { reason: 'mount' })
    expect(loader).toHaveBeenCalledTimes(4)
    answers[3]?.(4)
    const second = await joinedAgain
    expect(second.kind === 'value' && !second.stale && second.data.total).toBe(4)
    expect(await currentAgain).toEqual(second)
  })

  describe('a read asked for after its entry changed while an older read is out', () => {
    const ABORTED: ApiError = { kind: 'aborted', status: null, code: null, message: 'aborted', retryable: false }
    let signals: AbortSignal[]
    let answers: Array<(total: number) => void>
    const readKeepers = () => vi.fn((signal: AbortSignal) => {
      signals.push(signal)
      return new Promise<Result<{ total: number } | null, ApiError>>((resolve) => {
        answers.push((total) => resolve(ok({ total })))
        signal.addEventListener('abort', () => resolve(err(ABORTED)), { once: true })
      })
    })

    beforeEach(() => {
      signals = []
      answers = []
    })

    it('lets the older read answer and reads once more after it, for everyone who asked', async () => {
      const loader = readKeepers()
      const lastLoader = readKeepers()
      const first = cache.fetch('keepers', loader, { topics: ['keeper'] })
      cache.invalidateTopic('keeper')
      const second = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      cache.invalidateTopic('keeper')
      const third = cache.fetch('keepers', lastLoader, { topics: ['keeper'], reason: 'sse' })
      // Nothing was cancelled and nothing more was sent while the first read is out.
      expect(loader).toHaveBeenCalledTimes(1)
      expect(signals[0]?.aborted).toBe(false)

      answers[0]?.(1)
      const older = await first
      expect(older.kind === 'value' && older.stale && older.data.total).toBe(1)
      // One read follows, with the last caller's loader.
      expect(loader).toHaveBeenCalledTimes(1)
      expect(lastLoader).toHaveBeenCalledTimes(1)
      answers[1]?.(2)
      const fresh = await second
      expect(fresh.kind === 'value' && !fresh.stale && fresh.data.total).toBe(2)
      expect(await third).toEqual(fresh)
    })

    it('drops the waiting read when the session changes', async () => {
      const loader = readKeepers()
      void cache.fetch('keepers', loader, { topics: ['keeper'] })
      cache.invalidateTopic('keeper')
      const waiting = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      bumpSessionEpoch()
      expect(signals[0]?.aborted).toBe(true)
      expect((await waiting).kind).toBe('loading')
      expect(loader).toHaveBeenCalledTimes(1)
    })

    it('settles a cancelled follow-up with the failure that it would have replaced', async () => {
      const failure: ApiError = { kind: 'server', status: 500, code: null, message: 'offline', retryable: true }
      const first = cache.fetch<{ total: number }>('keepers', async () => err(failure))
      cache.invalidateKey('keepers')
      let live = true
      const next = readKeepers()
      const waiting = cache.fetch('keepers', next, { reason: 'sse', shouldStartQueued: () => live })
      live = false
      expect(await first).toEqual(observedFailed(failure))
      expect(await waiting).toEqual(observedFailed(failure))
      expect(next).not.toHaveBeenCalled()
      expect(cache.isFetching('keepers')).toBe(false)
    })

    it('drops a queued read at the wait limit without aborting the original request', async () => {
      vi.useFakeTimers()
      try {
        const loader = readKeepers()
        const first = cache.fetch('keepers', loader)
        cache.invalidateKey('keepers')
        let live = true
        const waiting = cache.fetch('keepers', loader, { reason: 'sse', shouldStartQueued: () => live })
        live = false
        vi.advanceTimersByTime(DEFAULT_GET_TIMEOUT_MS)
        expect(signals[0]?.aborted).toBe(false)
        expect(loader).toHaveBeenCalledOnce()
        expect(await waiting).toEqual(observedLoading())
        answers[0]?.(1)
        expect(await first).toMatchObject({ kind: 'value', data: { total: 1 }, stale: true })
      } finally {
        vi.useRealTimers()
      }
    })

    it('still lets a manual read cancel the older read, and the waiting read joins the manual one', async () => {
      const loader = readKeepers()
      void cache.fetch('keepers', loader, { topics: ['keeper'] })
      cache.invalidateTopic('keeper')
      const waiting = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      const manual = cache.fetch('keepers', loader, { reason: 'manual' })
      expect(signals[0]?.aborted).toBe(true)
      expect(loader).toHaveBeenCalledTimes(2)
      answers[1]?.(5)
      const read = await manual
      expect(read.kind === 'value' && read.data.total).toBe(5)
      expect(await waiting).toEqual(read)
      expect(loader).toHaveBeenCalledTimes(2)
    })

    it('leaves the failure, the absence or the throw the older read ends with to the read that follows it', async () => {
      type Outcome = Result<{ total: number } | null, ApiError> | Error
      const settles: Array<(outcome: Outcome) => void> = []
      const loader = vi.fn(() => new Promise<Result<{ total: number } | null, ApiError>>((resolve, reject) => {
        settles.push((outcome) => (outcome instanceof Error ? reject(outcome) : resolve(outcome)))
      }))
      const seed = cache.fetch('keepers', loader, { topics: ['keeper'] })
      settles[0]?.(ok({ total: 1 }))
      await seed

      const serverError: ApiError = { kind: 'server', status: 500, code: null, message: 'boom', retryable: false }
      const endings: readonly Outcome[] = [err(serverError), ok(null), new Error('the loader threw')]
      for (const [i, ending] of endings.entries()) {
        cache.invalidateTopic('keeper')
        const older = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
        cache.invalidateTopic('keeper')
        const following = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
        settles[1 + 2 * i]?.(ending)
        const shown = await older
        expect(shown.kind === 'value' && shown.stale && shown.data.total).toBe(1)
        await vi.waitFor(() => expect(loader).toHaveBeenCalledTimes(3 + 2 * i))
        settles[2 + 2 * i]?.(ok({ total: 1 }))
        await following
      }

      // A read nothing follows reports its failure.
      cache.invalidateTopic('keeper')
      const alone = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      settles[1 + 2 * endings.length]?.(err(serverError))
      expect((await alone).kind).toBe('failed')
    })

    it('answers the waiting read with the manual read even when the read it replaced never ends', async () => {
      // A loader that does not stop when it is cancelled.
      const neverEnds = vi.fn(() => new Promise<Result<{ total: number } | null, ApiError>>(() => {}))
      const loader = readKeepers()
      void cache.fetch('keepers', neverEnds, { topics: ['keeper'] })
      cache.invalidateTopic('keeper')
      const waiting = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      const manual = cache.fetch('keepers', loader, { reason: 'manual' })
      answers[0]?.(5)
      const read = await manual
      expect(read.kind === 'value' && read.data.total).toBe(5)
      expect(await waiting).toEqual(read)
      expect(loader).toHaveBeenCalledTimes(1)
    })

    it('starts the waiting read before anyone who awaited the older read hears that it ended', async () => {
      const loader = readKeepers()
      const first = cache.fetch('keepers', loader, { topics: ['keeper'] })
      // Someone awaits the read before a change queues one behind it.
      const heard = first.then(() => cache.isFetching('keepers'))
      cache.invalidateTopic('keeper')
      void cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      answers[0]?.(1)
      expect(await heard).toBe(true)
      expect(loader).toHaveBeenCalledTimes(2)
    })

    it('starts the waiting read even when the older read ends in an error', async () => {
      const loader = readKeepers()
      const first = cache.fetch('keepers', loader, { topics: ['keeper'] })
      cache.invalidateTopic('keeper')
      const waiting = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      const observed = cache.observe<{ total: number }>('keepers')
      const dispose = effect(() => {
        const cur = observed.value
        if (cur.kind === 'value' && cur.data.total === 1) throw new Error('a view failed while drawing')
      })
      try {
        answers[0]?.(1)
        await expect(first).rejects.toThrow('a view failed while drawing')
      } finally {
        dispose()
      }
      await vi.waitFor(() => expect(loader).toHaveBeenCalledTimes(2))
      answers[1]?.(2)
      const fresh = await waiting
      expect(fresh.kind === 'value' && fresh.data.total).toBe(2)
    })

    it('replaces the read it waits for once that read has been out for the dashboard GET timeout', async () => {
      vi.useFakeTimers()
      try {
        // A request the server never answers, from a loader that does not stop when it is cancelled.
        const neverEnds = vi.fn((signal: AbortSignal) => {
          signals.push(signal)
          return new Promise<Result<{ total: number } | null, ApiError>>(() => {})
        })
        const loader = readKeepers()
        void cache.fetch('keepers', neverEnds, { topics: ['keeper'] })
        nowMs += 30_000
        cache.invalidateTopic('keeper')
        const waiting = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
        // The limit counts from the start of the read out, not from the wait.
        vi.advanceTimersByTime(DEFAULT_GET_TIMEOUT_MS - 30_000 - 1)
        expect(loader).not.toHaveBeenCalled()
        vi.advanceTimersByTime(1)
        expect(signals[0]?.aborted).toBe(true)
        expect(loader).toHaveBeenCalledTimes(1)
        answers[0]?.(2)
        const read = await waiting
        expect(read.kind === 'value' && !read.stale && read.data.total).toBe(2)
      } finally {
        vi.useRealTimers()
      }
    })

    it('answers the waiting read with the read that replaces the read out after invalidateAll', async () => {
      const loader = readKeepers()
      const queuedLoader = readKeepers()
      void cache.fetch('keepers', loader, { topics: ['keeper'] })
      cache.invalidateTopic('keeper')
      const waiting = cache.fetch('keepers', queuedLoader, { topics: ['keeper'], reason: 'sse' })
      cache.invalidateAll()
      const replacing = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      expect(signals[0]?.aborted).toBe(true)
      answers[1]?.(4)
      const read = await replacing
      expect(read.kind === 'value' && read.data.total).toBe(4)
      expect(await waiting).toEqual(read)
      expect(queuedLoader).not.toHaveBeenCalled()
    })

    it('lets the first read after invalidateAll replace the read out instead of waiting for it', async () => {
      const loader = readKeepers()
      const lost = cache.fetch('keepers', loader, { topics: ['keeper'] })
      cache.invalidateAll()
      const after = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      expect(signals[0]?.aborted).toBe(true)
      expect(loader).toHaveBeenCalledTimes(2)
      // The replaced read answers with what it left behind.
      expect((await lost).kind).toBe('loading')

      // Only that first read replaces: a change after it waits as before.
      cache.invalidateTopic('keeper')
      const queued = cache.fetch('keepers', loader, { topics: ['keeper'], reason: 'sse' })
      expect(signals[1]?.aborted).toBe(false)
      expect(loader).toHaveBeenCalledTimes(2)
      answers[1]?.(2)
      const read = await after
      expect(read.kind === 'value' && read.stale && read.data.total).toBe(2)
      await vi.waitFor(() => expect(loader).toHaveBeenCalledTimes(3))
      answers[2]?.(3)
      const fresh = await queued
      expect(fresh.kind === 'value' && !fresh.stale && fresh.data.total).toBe(3)
    })
  })

  it('reads again after a loader that throws before it awaits', async () => {
    const loader = vi.fn((): Promise<Result<{ total: number } | null, ApiError>> => {
      throw new Error('thrown before the read started')
    })
    expect((await cache.fetch('keepers', loader)).kind).toBe('failed')
    expect(cache.isFetching('keepers')).toBe(false)
    expect((await cache.fetch('keepers', loader)).kind).toBe('failed')
    expect(loader).toHaveBeenCalledTimes(2)
  })

  it('marks topic subscribers stale lazily on invalidateTopic and clears all entries on sessionEpoch bump', async () => {
    let calls = 0
    const loader = vi.fn(async () => {
      calls += 1
      return ok({ v: calls })
    })

    await cache.fetch('board:list', loader, { ttlMs: 30_000, topics: ['board_changed'] })
    const obsSignal = cache.observe<{ v: number }>('board:list')
    expect(obsSignal.value.kind === 'value' && obsSignal.value.stale).toBe(false)

    // Topic invalidation marks stale without firing a fetch immediately
    const invalidated = cache.invalidateTopic('board_changed')
    expect(invalidated).toBe(1)
    expect(calls).toBe(1)
    expect(obsSignal.value.kind === 'value' && obsSignal.value.stale).toBe(true)

    // Next read refreshes cleanly
    await cache.fetch('board:list', loader, { ttlMs: 30_000, reason: 'route' })
    expect(calls).toBe(2)
    expect(obsSignal.value.kind === 'value' && obsSignal.value.stale).toBe(false)

    // Epoch bump clears cache back to loading
    bumpSessionEpoch()
    expect(obsSignal.value.kind).toBe('loading')
  })

  it('maps null payload and 404 not_found to Observed absent', async () => {
    const nullRes = await cache.fetch('empty', async () => ok(null))
    expect(nullRes.kind).toBe('absent')

    const nfRes = await cache.fetch('missing', async () =>
      err({ kind: 'not_found', status: 404, code: 'not_found', message: 'gone', retryable: false }),
    )
    expect(nfRes.kind).toBe('absent')
  })

  it('catches loader exceptions cleanly into Observed failed without wedging in loading', async () => {
    const failed = await cache.fetch('exploding', async () => {
      throw new Error('unexpected json parse boom')
    })
    expect(failed.kind).toBe('failed')
    if (failed.kind === 'failed') {
      expect(failed.error.code).toBe('loader_threw')
      expect(failed.error.message).toContain('unexpected json parse boom')
      expect(failed.retryable).toBe(true)
    }

    // Subsequent fetch is NOT wedged by a stale inFlight promise
    const recovered = await cache.fetch('exploding', async () => ok({ ok: true }))
    expect(recovered.kind).toBe('value')
  })

  it('batches multi-topic invalidation and avoids redundant stale emissions on refresh', async () => {
    await Promise.all([
      cache.fetch('k1', async () => ok('v1'), { ttlMs: 30_000, topics: ['keeper', 'shell'] }),
      cache.fetch('k2', async () => ok('v2'), { ttlMs: 30_000, topics: ['keeper', 'keeper_turn'] }),
    ])
    const s1 = cache.observe<string>('k1')
    const s2 = cache.observe<string>('k2')

    let runs = 0
    const dispose = effect(() => {
      void s1.value
      void s2.value
      runs += 1
    })
    expect(runs).toBe(1)

    const count = cache.invalidateTopics(['keeper', 'shell', 'keeper_turn'])
    expect(count).toBe(2)
    expect(runs).toBe(2) // Single batched flush across both entries & overlapping topics

    // Starting a fetch for an already-stale value must NOT emit a duplicate stale render
    let resolveNext!: (v: ReturnType<typeof ok<string>>) => void
    const pending = cache.fetch<string>(
      'k1',
      () => new Promise<ReturnType<typeof ok<string>>>((r) => { resolveNext = r }),
      { ttlMs: 30_000, reason: 'sse' },
    )
    expect(runs).toBe(2)
    resolveNext(ok('v1-next'))
    await pending
    expect(runs).toBe(3)
    dispose()
  })

  it('preserves absent state during background sse/route refreshes without flashing loading', async () => {
    await cache.fetch<string>('queue:empty', async () => ok(null), {
      ttlMs: 30_000,
      topics: ['queue'],
      reason: 'mount',
    })
    const sig = cache.observe<string>('queue:empty')
    expect(sig.value.kind).toBe('absent')

    const seenKinds: string[] = []
    const dispose = effect(() => {
      seenKinds.push(sig.value.kind)
    })
    expect(seenKinds).toEqual(['absent'])

    // Background SSE invalidation + refetch that stays absent must emit ZERO loading flash or extra signal churn
    cache.invalidateTopic('queue')
    let resolveBg!: (v: ReturnType<typeof ok<string | null>>) => void
    const bg = cache.fetch<string>(
      'queue:empty',
      () => new Promise<ReturnType<typeof ok<string | null>>>((r) => { resolveBg = r }),
      { ttlMs: 30_000, topics: ['queue'], reason: 'sse' },
    )
    expect(sig.value.kind).toBe('absent')
    resolveBg(ok(null))
    await bg
    expect(seenKinds).toEqual(['absent'])

    // Explicit manual refresh still transitions to loading honestly
    let resolveManual!: (v: ReturnType<typeof ok<string | null>>) => void
    const manual = cache.fetch<string>(
      'queue:empty',
      () => new Promise<ReturnType<typeof ok<string | null>>>((r) => { resolveManual = r }),
      { ttlMs: 30_000, topics: ['queue'], reason: 'manual' },
    )
    expect(sig.value.kind).toBe('loading')
    resolveManual(ok('item-1'))
    await manual
    expect(seenKinds).toEqual(['absent', 'loading', 'value'])
    dispose()
  })
})
