// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import type { ObserverFrame } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { standingOf, UNVERIFIED } from '../runtime/runtime-standing.test-fixture'
import { standingShortLabel } from '../runtime/standing-view'
import type { RuntimeResolvedPayload, RuntimeStanding } from '../runtime/types'
import { KeeperRuntimePicker } from './keeper-runtime-picker'
import { laneOpenings, runtimePickerRows } from './keeper-runtime-picker-model'

const observerListeners = new Set<(frame: ObserverFrame) => void>()

vi.mock('../../core/observer', async () => {
  const actual = await vi.importActual<typeof import('../../core/observer')>('../../core/observer')
  return {
    ...actual,
    subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
      observerListeners.add(listener)
      return () => {
        observerListeners.delete(listener)
      }
    },
  }
})

// As core/observer.ts dispatches a frame: the cache entries under its topics
// go stale first, then the listeners run.
function emitFrame(frame: ObserverFrame, topics: readonly string[]): void {
  resourceCache.invalidateTopics(new Set(topics))
  for (const listener of observerListeners) listener(frame)
}

const VERIFIED = standingOf('verified')
const DEFERRED = standingOf('deferred', 'window', 1_900_000_000)

function runtime(id: string, providerId: string, standing: RuntimeStanding) {
  return {
    id,
    provider: `${providerId} account`,
    provider_id: providerId,
    model: `model of ${id}`,
    effective_max_context: 128000,
    max_context_source: 'capability',
    max_output_tokens: 16384,
    is_local: false,
    is_default: false,
    quota_rest: null,
    standing,
    last_success: null,
  }
}

// One declared lane, a declared lane named like a runtime, an undeclared lane
// a bare runtime assignment makes, and runtimes on three accounts.
const RESOLVED: RuntimeResolvedPayload = {
  config_path: null,
  default_route: null,
  default_runtime: null,
  runtimes: [
    runtime('held.a', 'held', DEFERRED),
    runtime('held.b', 'held', UNVERIFIED),
    runtime('quiet.a', 'quiet', standingOf('blocked_account', 'payment')),
    runtime('live.a', 'live', VERIFIED),
    runtime('live.same', 'live', VERIFIED),
  ],
  lanes: [
    { id: 'team', declared: true, runtime_ids: ['held.a', 'live.a', 'gone.x'] },
    { id: 'live.same', declared: true, runtime_ids: ['live.a'] },
    { id: 'held.b', declared: false, runtime_ids: ['held.b'] },
  ],
  exact_lanes: { state: 'read', lanes: [] },
  assignments: [],
}

const CHOICES = ['team', 'live.same', 'held.a', 'held.b', 'quiet.a', 'live.a', 'ghost']

describe('runtimePickerRows', () => {
  it('puts every choice in exactly one place, a declared lane before a runtime of its name', () => {
    const rows = runtimePickerRows(CHOICES, RESOLVED, 'team', '')

    const laneIds = rows.lanes.map((lane) => lane.id)
    const runtimeIds = rows.accounts.flatMap((a) => [...a.open, ...a.heldBack].map((rt) => rt.id))
    expect(laneIds).toEqual(['team', 'live.same'])
    expect(rows.unmatched).toEqual(['ghost'])
    expect([...laneIds, ...runtimeIds, ...rows.unmatched].sort()).toEqual([...CHOICES].sort())
    // A candidate the document does not list keeps its id and no standing.
    expect(rows.lanes[0]?.candidates.map((c) => c.kind)).toEqual(['runtime', 'runtime', 'unknown'])
  })

  it('folds held-back runtimes inside their account and lists an account that answered first', () => {
    const rows = runtimePickerRows(CHOICES, RESOLVED, 'team', '')

    expect(rows.accounts.map((a) => a.providerId)).toEqual(['live', 'held', 'quiet'])
    const held = rows.accounts.find((a) => a.providerId === 'held')
    expect(held?.open.map((rt) => rt.id)).toEqual(['held.b'])
    expect(held?.heldBack.map((rt) => rt.id)).toEqual(['held.a'])
    expect(rows.runtimeCounts).toEqual({ verified: 1, unverified: 1, deferred: 1, blocked: 0, blocked_account: 1 })
  })

  it('names the first candidate not held back, and none when every candidate is held back', () => {
    const rows = runtimePickerRows(CHOICES, RESOLVED, 'team', '')
    const team = rows.lanes.find((lane) => lane.id === 'team')
    if (team === undefined) throw new Error('team lane missing')

    const openings = laneOpenings(team)
    expect(openings.open).toBe(1)
    expect(openings.first?.position).toBe(2)
    expect(openings.first?.runtime.id).toBe('live.a')
    expect(openings.unknown).toBe(1)
    expect(laneOpenings({ ...team, candidates: team.candidates.slice(0, 1) })).toEqual({ first: null, open: 0, unknown: 0 })
  })

  it('filters rows by name but keeps the current value', () => {
    const rows = runtimePickerRows(CHOICES, RESOLVED, 'team', 'no such name')

    expect(rows.lanes).toEqual([])
    expect(rows.accounts).toEqual([])
    expect(rows.current.kind).toBe('lane')
    // A lane matches through its candidates too.
    expect(runtimePickerRows(CHOICES, RESOLVED, 'team', 'model of held.a').lanes.map((l) => l.id)).toEqual(['team'])
  })
})

describe('KeeperRuntimePicker', () => {
  beforeEach(() => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
  })

  function stubResolved(reply: () => Response) {
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      const { pathname } = new URL(String(input), window.location.origin)
      if (pathname === '/api/v1/runtime/resolved') return reply()
      return new Response('{}', { headers: { 'Content-Type': 'application/json' } })
    }))
  }

  // `open` reaches the element as a boolean: a closed fold carries no `open`
  // attribute at all, not `open="false"`, which a browser would show open.
  it('opens the runtime fold for a runtime picked when the field opened, and for a search', async () => {
    stubResolved(() => new Response(JSON.stringify(RESOLVED), { headers: { 'Content-Type': 'application/json' } }))
    const fold = (view: ReturnType<typeof render>) =>
      view.container.querySelector<HTMLDetailsElement>('details.kp-rtpick-runtimes')

    const lanePicked = render(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value="team" saved="team" onPick=${vi.fn()} />
    `)
    await lanePicked.findByText('레인 2개')
    expect(fold(lanePicked)?.hasAttribute('open')).toBe(false)
    fireEvent.input(lanePicked.getByLabelText('런타임 찾기'), { target: { value: 'model of' } })
    await waitFor(() => expect(fold(lanePicked)?.open).toBe(true))
    cleanup()

    const runtimePicked = render(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value="live.a" saved="live.a" onPick=${vi.fn()} />
    `)
    await runtimePicked.findByText('레인 2개')
    expect(fold(runtimePicked)?.open).toBe(true)
  })

  it('picks a lane by its row and names each candidate with its standing', async () => {
    stubResolved(() => new Response(JSON.stringify(RESOLVED), { headers: { 'Content-Type': 'application/json' } }))
    const onPick = vi.fn()
    const view = render(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value="live.same" saved="live.same" onPick=${onPick} />
    `)

    await view.findByText('레인 2개')
    const team = view.container.querySelector<HTMLButtonElement>('button[data-choice="team"]')
    expect(team?.textContent).toContain(standingShortLabel(DEFERRED))
    expect(team?.textContent).toContain('상태 모름')
    fireEvent.click(team as HTMLButtonElement)
    expect(onPick).toHaveBeenCalledWith('team')
    expect(view.container.querySelector('button[data-choice="live.same"]')?.getAttribute('aria-pressed')).toBe('true')
  })

  it('reads the standing again when the server says it moved', async () => {
    let reads = 0
    const blocked = {
      ...RESOLVED,
      runtimes: RESOLVED.runtimes.map((rt) => (rt.id === 'live.a' ? { ...rt, standing: standingOf('blocked', 'credential') } : rt)),
    }
    stubResolved(() => {
      reads += 1
      return new Response(JSON.stringify(reads === 1 ? RESOLVED : blocked), { headers: { 'Content-Type': 'application/json' } })
    })
    const view = render(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value="team" saved="team" onPick=${vi.fn()} />
    `)
    const teamRow = () => view.container.querySelector('button[data-choice="team"] .kp-rtpick-standing')?.textContent ?? ''
    await waitFor(() => expect(teamRow()).toContain('model of live.a'))

    emitFrame({ id: 'evt-1', event: 'invalidation', data: { topic: 'provider_standing' }, raw: '' }, ['provider_standing'])

    await waitFor(() => expect(reads).toBe(2))
    await waitFor(() => expect(teamRow()).not.toContain('model of live.a'))
    expect(teamRow()).toContain('상태 모름 1개')
  })

  it('leaves the picked value alone when it is picked again, and marks a value not yet saved', async () => {
    stubResolved(() => new Response(JSON.stringify(RESOLVED), { headers: { 'Content-Type': 'application/json' } }))
    const onPick = vi.fn()
    const view = render(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value="team" saved="live.same" onPick=${onPick} />
    `)

    await view.findByText('고른 값 · 저장 전')
    fireEvent.click(view.container.querySelector('button[data-choice="team"]') as HTMLButtonElement)
    expect(onPick).not.toHaveBeenCalled()
    expect(view.container.querySelector('.kp-rtpick-current')?.textContent).toContain('live.same')
  })

  it('falls back to the runtime select and says so when the runtime document cannot be read', async () => {
    stubResolved(() => new Response('{"error":"nope"}', { status: 500, headers: { 'Content-Type': 'application/json' } }))
    const onPick = vi.fn()
    const view = render(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value="team" saved="team" onPick=${onPick} />
    `)

    await view.findByText('런타임 상태를 읽지 못해 상태 없이 보여요.')
    fireEvent.change(view.getByLabelText('runtime.assignments.runtime'), { target: { value: 'ghost' } })
    expect(onPick).toHaveBeenCalledWith('ghost')
  })
})
