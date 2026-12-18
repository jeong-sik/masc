// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import type { ObserverFrame } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import { standingOf, UNVERIFIED } from '../runtime/runtime-standing.test-fixture'
import type { RuntimeResolvedPayload, RuntimeStanding } from '../runtime/types'
import { KeeperRuntimePicker } from './keeper-runtime-picker'
import { runtimeTargetOffer } from '../runtime/runtime-target-offer'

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

// A declared lane with a verified runtime, a declared lane named like an
// unverified runtime, a declared lane whose runtimes are all held back, an
// undeclared lane a bare runtime assignment makes, and runtimes on three
// accounts. Only `live.a` has answered.
const RESOLVED: RuntimeResolvedPayload = {
  config_path: null,
  default_route: null,
  spare_lane: null,
  default_runtime: null,
  runtimes: [
    runtime('held.a', 'held', DEFERRED),
    runtime('held.b', 'held', UNVERIFIED),
    runtime('quiet.a', 'quiet', standingOf('blocked_account', 'payment')),
    runtime('live.a', 'live', VERIFIED),
    runtime('live.same', 'live', UNVERIFIED),
  ],
  lanes: [
    { id: 'team', declared: true, runtime_ids: ['held.a', 'live.a', 'gone.x'] },
    { id: 'live.same', declared: true, runtime_ids: ['live.a'] },
    { id: 'stuck', declared: true, runtime_ids: ['held.a', 'quiet.a'] },
    { id: 'held.b', declared: false, runtime_ids: ['held.b'] },
  ],
  exact_lanes: { state: 'read', lanes: [] },
  assignments: [],
}

const CHOICES = ['team', 'live.same', 'stuck', 'held.a', 'held.b', 'quiet.a', 'live.a', 'ghost']

describe('runtimeTargetOffer', () => {
  it('splits lanes and runtimes by whether they are known to answer', () => {
    const view = runtimeTargetOffer(CHOICES, RESOLVED, { current: 'team', saved: 'team' }, '')

    // `live.same` is offered as the lane: a declared lane wins over the
    // unverified runtime of its name. Undocumented values are not offered.
    expect(view.lanes.map((lane) => lane.id)).toEqual(['team', 'live.same'])
    expect(view.runtimes.map((rt) => rt.id)).toEqual(['live.a'])
    // Held-back and never-answered values are offered apart, so a field can
    // still reach them after a restart or before their first call.
    expect(view.unconfirmedLanes.map((lane) => lane.id)).toEqual(['stuck'])
    expect(view.unconfirmedRuntimes.map((rt) => rt.id)).toEqual(['held.a', 'held.b', 'quiet.a'])
  })

  it('filters by name, a lane also through its runtimes, and describes the held values whatever the query', () => {
    const view = runtimeTargetOffer(CHOICES, RESOLVED, { current: 'stuck', saved: '' }, 'held')

    expect(view.lanes.map((lane) => lane.id)).toEqual(['team'])
    expect(view.runtimes).toEqual([])
    expect(view.unconfirmedLanes.map((lane) => lane.id)).toEqual(['stuck'])
    expect(view.unconfirmedRuntimes.map((rt) => rt.id)).toEqual(['held.a', 'held.b'])
    expect(view.current?.kind).toBe('lane')
    expect(view.saved).toBeNull()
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

  function stubResolved(reply: () => Response | Promise<Response>) {
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (isRuntimeResolvedGqlUrl(url)) return reply()
      return new Response('{}', { headers: { 'Content-Type': 'application/json' } })
    }))
  }

  const replyResolved = (doc: RuntimeResolvedPayload = RESOLVED) => () =>
    new Response(
      JSON.stringify(runtimeResolvedGqlBody(doc as unknown as Record<string, unknown>)),
      { headers: { 'Content-Type': 'application/json' } },
    )

  function renderPicker(value: string, saved: string, onPick = vi.fn()) {
    const view = render(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value=${value} saved=${saved} onPick=${onPick} />
    `)
    const ids = (selector: string) =>
      [...view.container.querySelectorAll(`${selector} button[data-choice]`)].map((b) => b.getAttribute('data-choice'))
    const toggle = () => view.getByRole('button', { name: '바꾸기' })
    return {
      view,
      onPick,
      toggle,
      current: () => view.container.querySelector('.kp-rtpick-current')?.textContent ?? '',
      open: () => fireEvent.click(toggle()),
      choose: (id: string) => fireEvent.click(view.container.querySelector(`button[data-choice="${id}"]`) as HTMLButtonElement),
      offered: () => ids(''),
      lanes: () => ids('section[aria-label="레인"]'),
      runtimes: () => ids('section[aria-label="런타임"]'),
      unconfirmed: () => ids('section[aria-label="응답 확인 전"]'),
    }
  }

  it('shows the value it holds, and opens only what is known to answer', async () => {
    stubResolved(replyResolved())
    const picker = renderPicker('team', 'team')

    await waitFor(() => expect(picker.current()).toContain('team'))
    expect(picker.offered()).toEqual([])
    expect(picker.toggle().getAttribute('aria-expanded')).toBe('false')

    picker.open()
    expect(picker.toggle().getAttribute('aria-expanded')).toBe('true')
    expect(picker.lanes()).toEqual(['team', 'live.same'])
    expect(picker.runtimes()).toEqual(['live.a'])
    expect(picker.unconfirmed()).toEqual([])
    expect(picker.offered()).toEqual(['team', 'live.same', 'live.a'])
  })

  it('keeps one Tab stop for results and navigates both sections without changing a draft', async () => {
    stubResolved(replyResolved())
    const picker = renderPicker('team', 'team')
    await waitFor(() => expect(picker.current()).toContain('team'))
    expect(picker.toggle().hasAttribute('aria-controls')).toBe(false)
    picker.open()
    const search = picker.view.getByRole('searchbox')
    const results = picker.view.getByRole('toolbar')
    const [first, middle, last] = results.querySelectorAll('button')
    expect(document.activeElement).toBe(search)
    expect(document.getElementById(picker.toggle().getAttribute('aria-controls')!)?.contains(results)).toBe(true)
    const key = (key: string, options: KeyboardEventInit = {}) =>
      fireEvent.keyDown(document.activeElement!, { key, ...options })
    expect(key('Home')).toBe(true)
    expect(key('ArrowUp', { altKey: true })).toBe(true)
    expect(key('ArrowDown', { isComposing: true })).toBe(true)
    expect(key('Escape', { keyCode: 229 })).toBe(true)
    expect(document.activeElement).toBe(search)
    key('ArrowUp')
    expect(document.activeElement).toBe(last)
    key('Home')
    expect(document.activeElement).toBe(first)
    key('ArrowDown')
    expect(document.activeElement).toBe(middle)
    expect([...results.querySelectorAll('button')].filter((b) => b.tabIndex === 0)).toEqual([middle])
    key('End')
    expect(document.activeElement).toBe(last)
    key('Home')
    key('ArrowUp')
    expect(document.activeElement).toBe(search)
    key('ArrowDown')
    expect(document.activeElement).toBe(first)
    expect(picker.onPick).not.toHaveBeenCalled()
    key('Escape')
    expect(document.activeElement).toBe(picker.toggle())
  })

  it('picks a choice, closes the list with focus back on its button, and names the saved value', async () => {
    stubResolved(replyResolved())
    const picker = renderPicker('team', 'team')
    await waitFor(() => expect(picker.current()).toContain('team'))

    picker.open()
    picker.choose('live.a')
    expect(picker.onPick).toHaveBeenCalledWith('live.a')
    expect(picker.offered()).toEqual([])
    expect(document.activeElement).toBe(picker.toggle())

    picker.view.rerender(html`
      <${KeeperRuntimePicker} fullKey="runtime.assignments.runtime" choices=${CHOICES} value="team" saved="live.a" onPick=${picker.onPick} />
    `)
    expect(picker.current()).toContain('저장 전 · 저장된 값 model of live.a (live account)')
  })

  // A new draft would drop the config tab's preview of the same change.
  it('leaves the value alone when it is picked again', async () => {
    stubResolved(replyResolved())
    const picker = renderPicker('team', 'team')
    await waitFor(() => expect(picker.current()).toContain('team'))

    picker.open()
    expect(picker.view.container.querySelector('button[data-choice="team"]')?.getAttribute('aria-pressed')).toBe('true')
    picker.choose('team')
    expect(picker.onPick).not.toHaveBeenCalled()
  })

  it('searches by name and closes on Escape with focus back on its button', async () => {
    stubResolved(replyResolved())
    const picker = renderPicker('team', 'team')
    await waitFor(() => expect(picker.current()).toContain('team'))

    picker.open()
    const search = picker.view.getByLabelText('런타임 찾기')
    fireEvent.input(search, { target: { value: 'held' } })
    expect(picker.lanes()).toEqual(['team'])
    expect(picker.unconfirmed()).toEqual(['stuck', 'held.a', 'held.b'])

    fireEvent.keyDown(search, { key: 'Escape' })
    expect(picker.view.queryByLabelText('런타임 찾기')).toBeNull()
    expect(document.activeElement).toBe(picker.toggle())
  })

  // After a restart nothing reads verified, and a runtime never called never
  // would: a search reaches it, and picking it sets the value.
  it('finds by name what is not known to answer and picks it', async () => {
    stubResolved(replyResolved())
    const picker = renderPicker('team', 'team')
    await waitFor(() => expect(picker.current()).toContain('team'))

    picker.open()
    fireEvent.input(picker.view.getByLabelText('런타임 찾기'), { target: { value: 'quiet' } })
    expect(picker.offered()).toEqual(['stuck', 'quiet.a'])
    expect(picker.unconfirmed()).toEqual(['stuck', 'quiet.a'])

    picker.choose('quiet.a')
    expect(picker.onPick).toHaveBeenCalledWith('quiet.a')
    expect(document.activeElement).toBe(picker.toggle())
  })

  it('says when the lane it holds has no runtime known to answer', async () => {
    stubResolved(replyResolved())
    const picker = renderPicker('stuck', 'stuck')

    await waitFor(() => expect(picker.current()).toContain('stuck'))
    expect(picker.current()).toContain('확인된 런타임 없음')
  })

  it('reads the standing again when the server says it moved', async () => {
    let reads = 0
    const blocked = {
      ...RESOLVED,
      runtimes: RESOLVED.runtimes.map((rt) => (rt.id === 'live.a' ? { ...rt, standing: standingOf('blocked', 'credential') } : rt)),
    }
    stubResolved(() => {
      reads += 1
      return replyResolved(reads === 1 ? RESOLVED : blocked)()
    })
    const picker = renderPicker('team', 'team')
    await waitFor(() => expect(picker.current()).toContain('team'))
    picker.open()
    expect(picker.offered()).toEqual(['team', 'live.same', 'live.a'])

    const search = picker.view.getByRole('searchbox')
    fireEvent.keyDown(search, { key: 'ArrowDown' })
    expect(document.activeElement).not.toBe(search)
    emitFrame({ id: 'evt-1', event: 'invalidation', data: { topic: 'provider_standing' }, raw: '' }, ['provider_standing'])

    await waitFor(() => expect(reads).toBe(2))
    await waitFor(() => expect(picker.offered()).toEqual([]))
    expect(document.activeElement).toBe(search)
    expect(picker.view.getByRole('status').textContent).toContain('응답이 확인된 레인·런타임이 없어요.')
  })

  it.each([false, true])('preserves focus when replacing the fallback select (moved away=%s)', async (moved) => {
    let resolve!: (reply: Response) => void
    const pending = new Promise<Response>((done) => { resolve = done })
    stubResolved(() => pending)
    const picker = renderPicker('team', 'team')
    const select = picker.view.getByRole('combobox')
    const outside = document.createElement('input')
    document.body.append(outside)
    try {
      select.focus()
      if (moved) outside.focus()
      resolve(replyResolved()())
      const toggle = await picker.view.findByRole('button', { name: '바꾸기' })
      expect(document.activeElement).toBe(moved ? outside : toggle)
      expect(toggle.getAttribute('aria-expanded')).toBe('false')
      expect(picker.onPick).not.toHaveBeenCalled()
    } finally {
      outside.remove()
    }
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
