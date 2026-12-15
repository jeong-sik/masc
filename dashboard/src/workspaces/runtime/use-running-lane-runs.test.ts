// @vitest-environment happy-dom
import { act, cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache, type Observed } from '../../core'
import { extractObserverTopics, type ObserverFrame } from '../../core/observer'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import type { LaneRunsResponse } from '../../api/dashboard-exact-lane-runs'
import { RUN_REGISTRY_CHANGED_TOPIC, useRunningLaneRuns } from './use-running-lane-runs'

const listeners = vi.hoisted(() => ({
  frames: new Set<(frame: ObserverFrame) => void>(),
  reconnect: new Set<() => void>(),
  resync: new Set<(reason: string) => void>(),
}))
const fetchLaneRunsPageGql = vi.hoisted(() => vi.fn())

vi.mock('../../core/observer', async () => {
  const actual = await vi.importActual<typeof import('../../core/observer')>('../../core/observer')
  return {
    ...actual,
    subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
      listeners.frames.add(listener)
      return () => { listeners.frames.delete(listener) }
    },
    subscribeObserverReconnect: (listener: () => void) => {
      listeners.reconnect.add(listener)
      return () => { listeners.reconnect.delete(listener) }
    },
    subscribeObserverResync: (listener: (reason: string) => void) => {
      listeners.resync.add(listener)
      return () => { listeners.resync.delete(listener) }
    },
  }
})
vi.mock('../../api/dashboard-exact-lane-runs', async () => ({
  ...await vi.importActual<typeof import('../../api/dashboard-exact-lane-runs')>('../../api/dashboard-exact-lane-runs'),
  fetchLaneRunsPageGql,
}))

const PAGE: LaneRunsResponse = { runs: [], count: 0, total: 0, hasMore: false, generatedAt: '2026-12-10T00:00:00Z' }

/** What the observer does with a frame: drop the cached reads of its topics,
 *  then hand it to the listeners. */
function emit(data: Record<string, unknown>): void {
  const frame: ObserverFrame = { id: null, event: 'message', data, raw: JSON.stringify(data) }
  resourceCache.invalidateTopics(extractObserverTopics(frame))
  for (const listener of listeners.frames) listener(frame)
}

let seen: Observed<LaneRunsResponse> | null = null
function Probe() {
  seen = useRunningLaneRuns()
  return null
}

async function settle(): Promise<void> {
  await act(async () => { await Promise.resolve() })
}

describe('the open Exact lane runs the now tab reads (RFC quotas D13)', () => {
  beforeEach(() => {
    vi.useFakeTimers()
    resetAuthStateForTests()
    resourceCache.clearAll()
    fetchLaneRunsPageGql.mockReset()
    fetchLaneRunsPageGql.mockResolvedValue(ok(PAGE))
    seen = null
  })

  afterEach(() => {
    cleanup()
    vi.useRealTimers()
    resourceCache.clearAll()
    resetAuthStateForTests()
  })

  it('reads once on mount and once more for a burst of run changes', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${Probe} />`)
    await settle()
    expect(fetchLaneRunsPageGql).toHaveBeenCalledTimes(1)
    expect(fetchLaneRunsPageGql.mock.calls[0]?.[0]).toEqual({ status: 'running', limit: 200 })
    expect(seen?.kind).toBe('value')

    // Another topic does not read the runs again.
    emit({ type: 'keeper_turn_changed' })
    act(() => { vi.advanceTimersByTime(1_000) })
    expect(fetchLaneRunsPageGql).toHaveBeenCalledTimes(1)

    emit({ type: RUN_REGISTRY_CHANGED_TOPIC, registry: 'exact_lane' })
    emit({ type: RUN_REGISTRY_CHANGED_TOPIC, registry: 'verification' })
    emit({ type: RUN_REGISTRY_CHANGED_TOPIC, registry: 'goal_verification' })
    act(() => { vi.advanceTimersByTime(249) })
    expect(fetchLaneRunsPageGql).toHaveBeenCalledTimes(1)
    act(() => { vi.advanceTimersByTime(1) })
    await settle()
    expect(fetchLaneRunsPageGql).toHaveBeenCalledTimes(2)
  })

  it('keeps the last list through a re-read that fails for a passing reason', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${Probe} />`)
    await settle()
    fetchLaneRunsPageGql.mockResolvedValue(err({ kind: 'network', status: null, code: 'offline', message: 'server away', retryable: true }))
    emit({ type: RUN_REGISTRY_CHANGED_TOPIC, registry: 'exact_lane' })
    act(() => { vi.advanceTimersByTime(250) })
    await settle()
    expect(fetchLaneRunsPageGql).toHaveBeenCalledTimes(2)
    expect(seen?.kind).toBe('value')
    expect(seen?.kind === 'value' ? seen.refreshError?.message : null).toBe('server away')
  })

  it('reads again on a reconnect', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${Probe} />`)
    await settle()
    for (const listener of listeners.reconnect) listener()
    await settle()
    expect(fetchLaneRunsPageGql).toHaveBeenCalledTimes(2)
  })

  it('reads again on a resync, though the last read is inside its TTL', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${Probe} />`)
    await settle()
    for (const listener of listeners.resync) listener('observer_resync_required')
    await settle()
    expect(fetchLaneRunsPageGql).toHaveBeenCalledTimes(2)
  })

  it('sends no request for a session that is not Admin and reads absent', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    render(html`<${Probe} />`)
    await settle()
    expect(listeners.frames.size).toBe(0)
    expect(fetchLaneRunsPageGql).not.toHaveBeenCalled()
    expect(seen?.kind).toBe('absent')
  })
})
