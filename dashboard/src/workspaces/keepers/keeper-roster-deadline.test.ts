import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { keeperRosterSources } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isKeepersRosterGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
  parseKeepersGqlVariables,
} from '../../test-support/keepers-graphql'
import { keeperToolApprovalsData } from '../../test-support/keeper-tool-approvals'
import { loadPulseBundle, readPulseBundle } from '../pulse/pulse-data'
import {
  fetchKeeperChatControl,
  loadKeeperRoster,
  loadKeeperRosterSource,
  readKeeperRosterSources,
} from './keeper-roster-read'

const listing = makeKeepersRosterGqlEnvelope({ observer_instance_id: 'room', keepers: [{ name: 'studio', ownership: { kind: 'operator' } }] })
const turns = makeKeepersTurnsGqlEnvelope({ observer_instance_id: 'room', keepers: [{ keeper_name: 'studio', status: 'ok', turn: null }] })

// Headers arrived, but the server has not sent the JSON body yet.
function pendingBody(signal: AbortSignal) {
  return new Response(new ReadableStream({
    start(controller) {
      signal.addEventListener('abort', () => controller.error(new DOMException('Aborted', 'AbortError')), { once: true })
    },
  }), { headers: { 'Content-Type': 'application/json' } })
}

describe('Keeper roster read deadlines', () => {
  beforeEach(() => {
    vi.useFakeTimers()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })
  afterEach(() => {
    resourceCache.clearAll()
    resetAuthStateForTests()
    vi.unstubAllGlobals()
    vi.useRealTimers()
  })

  it('releases both initial reads after headers and lets the next mount read the same resources', async () => {
    const signals: AbortSignal[] = []
    vi.stubGlobal('fetch', async (path: string, init: RequestInit) => {
      signals.push(init.signal!)
      if (signals.length <= 2) return pendingBody(init.signal!)
      return Response.json(isKeepersRosterGqlUrl(String(path), init) ? listing : turns)
    })
    const initial = loadKeeperRoster()
    await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS)
    expect(signals.map(signal => signal.aborted)).toEqual([true, true])
    await initial
    const failure = { kind: 'failed', error: { kind: 'timeout', retryable: true } }
    expect(readKeeperRosterSources()).toMatchObject({ roster: failure, turns: failure })
    await loadKeeperRoster()
    expect(readKeeperRosterSources()).toMatchObject({
      roster: { kind: 'value', data: { rows: [{ name: 'studio' }] } },
      turns: { kind: 'value' },
    })
  })

  it('releases Pulse and Keepers roster requests independently at each reader deadline', async () => {
    const signals: AbortSignal[] = []
    vi.stubGlobal('fetch', async (path: string, init: RequestInit) => {
      const url = String(path)
      if (isKeepersRosterGqlUrl(url, init)) {
        signals.push(init.signal!)
        return signals.length <= 2 ? pendingBody(init.signal!) : Response.json(listing)
      }
      if (url.includes('/graphql')) return Response.json({ data: {
        ...keeperToolApprovalsData(), goals: { __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [] },
      } })
      return Response.json({ data: {}, keepers: [], posts: [] })
    })
    const pulse = loadPulseBundle()
    await vi.advanceTimersByTimeAsync(100)
    const roster = loadKeeperRosterSource('listing', 'mount')
    await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS - 100)
    expect(signals).toHaveLength(2)
    expect(signals[0]?.aborted).toBe(true)
    expect(signals[1]?.aborted).toBe(false)
    expect(readPulseBundle().keepers).toMatchObject({ kind: 'failed', error: { kind: 'timeout' } })
    await vi.advanceTimersByTimeAsync(100)
    expect(signals[1]?.aborted).toBe(true)
    await Promise.all([pulse, roster])
    await loadKeeperRosterSource('listing', 'mount')
    expect(signals).toHaveLength(3)
    expect(readKeeperRosterSources().roster).toMatchObject({ kind: 'value', stale: false })
  })

  it('keeps the last listing, reports turns_unread and reconciles the full roster after a named timeout', async () => {
    const paths: string[] = []
    let slow = false
    vi.stubGlobal('fetch', async (path: string, init: RequestInit) => {
      const url = String(path)
      paths.push(url)
      if (slow) return pendingBody(init.signal!)
      return Response.json(isKeepersRosterGqlUrl(url, init) ? listing : turns)
    })
    await loadKeeperRoster()
    slow = true
    resourceCache.invalidateKey(keeperRosterSources.listing)
    const named = loadKeeperRosterSource('listing', 'sse', 'studio')
    const control = fetchKeeperChatControl('studio')
    await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS)
    expect(paths.some(path => parseKeepersGqlVariables(path).name === 'studio')).toBe(true)
    expect(readKeeperRosterSources().roster).toMatchObject({
      kind: 'value', stale: true, data: { rows: [{ name: 'studio' }] }, refreshError: { kind: 'timeout' },
    })
    await named
    expect(await control).toEqual({ ok: false, error: 'turns_unread' })
    slow = false
    await loadKeeperRosterSource('listing', 'sse', 'studio')
    expect(parseKeepersGqlVariables(paths.at(-1) ?? '')).toMatchObject({ fresh: true })
    expect(readKeeperRosterSources().roster).toMatchObject({ kind: 'value', stale: false })
  })
})
