// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { standingOf, UNVERIFIED } from '../runtime/runtime-standing.test-fixture'
import { standingShortLabel } from '../runtime/standing-view'
import type { RuntimeResolvedPayload, RuntimeStanding } from '../runtime/types'
import { KeeperRuntimePicker } from './keeper-runtime-picker'
import { laneOpenings, runtimePickerRows } from './keeper-runtime-picker-model'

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
    expect(laneOpenings({ ...team, candidates: team.candidates.slice(0, 1) })).toEqual({ first: null, open: 0 })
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

  it('picks a lane by its row and names each candidate with its standing', async () => {
    stubResolved(() => new Response(JSON.stringify(RESOLVED), { headers: { 'Content-Type': 'application/json' } }))
    const onPick = vi.fn()
    const view = render(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value="live.same" onPick=${onPick} />
    `)

    await view.findByText('레인 2개')
    const team = view.container.querySelector<HTMLButtonElement>('button[data-choice="team"]')
    expect(team?.textContent).toContain(standingShortLabel(DEFERRED))
    expect(team?.textContent).toContain('상태 모름')
    fireEvent.click(team as HTMLButtonElement)
    expect(onPick).toHaveBeenCalledWith('team')
    expect(view.container.querySelector('button[data-choice="live.same"]')?.getAttribute('aria-pressed')).toBe('true')
  })

  it('shows the plain list and says so when the runtime document cannot be read', async () => {
    stubResolved(() => new Response('{"error":"nope"}', { status: 500, headers: { 'Content-Type': 'application/json' } }))
    const onPick = vi.fn()
    const view = render(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value="team" onPick=${onPick} />
    `)

    await view.findByText('런타임 상태를 읽지 못했어요. 이름만 보여요.')
    fireEvent.change(view.getByLabelText('runtime.assignments.runtime'), { target: { value: 'ghost' } })
    expect(onPick).toHaveBeenCalledWith('ghost')
  })
})
