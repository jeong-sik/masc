// @vitest-environment jsdom
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { describe, expect, it, vi } from 'vitest'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
  parseKeepersGqlVariables,
} from '../../test-support/keepers-graphql'
import { html } from '../../lib/html'
import { effect } from '@preact/signals-react'
import { act, render, fireEvent, waitFor, within } from '@testing-library/react'
import { formatObserved, observedValue, resourceCache } from '../../core/resource-cache'
import {
  keeperRosterSources,
  observerConnected,
  startObserverStream,
  subscribeObserverFrames,
} from '../../core/observer'
import { RoutedScreen } from '../../test-support/routed-screen'
import { loadKeeperRoster, loadKeeperRosterSource, readKeeperRosterSources } from './keeper-roster-read'
import { filterAndSortRoster, observeRosterContextPct } from './keeper-roster-view'
import { KeeperRoster } from './keeper-roster'
import { KeepersWorkspace } from './index'
import { finishObserver, makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('reading the Keeper roster', () => {
  setUpKeeperScreens()

  it.each([true, false])('reads a whole snapshot across Add-on wait support (server support %s)', async supported => {
    const keepers = ['alpha', 'beta'].map(name => makeRosterKeeper({ name }))
    const options: string[][] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url, init)) {
        return Response.json(makeKeepersRosterGqlEnvelope({ keepers }))
      }
      if (isKeepersTurnsGqlUrl(url, init)) {
        const selection = new URL(url, 'http://localhost').searchParams.getAll('keeperTurnPreparation')
        options.push(selection)
        const preparation = supported && selection[0] === 'addonStartWait'
          ? { phase: 'addon_start_wait', state: 'active', started_at_unix: 123 } : null
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [
          { keeper_name: 'alpha', status: 'ok', turn: {
            lane: 'chat', owner_key: 'current', interrupt_token: '1', started_at_unix: 122,
            preview_observed_through: 3,
            preview: { status_text: 'preparing', activity: 'preparing', revision: 3, preparation },
          } },
          { keeper_name: 'beta', status: 'ok', turn: null },
        ] }))
      }
      throw new Error('Unexpected request')
    }))
    await loadKeeperRoster('manual')
    expect(options).toEqual([['addonStartWait']])
    const { turns } = readKeeperRosterSources()
    if (turns.kind !== 'value') throw new Error('Missing turn snapshot')
    const preview = turns.data.get('alpha')?.active?.preview
    expect(turns.data.get('beta')?.status).toBe('ok')
    expect(preview?.activity).toBe('preparing')
    expect(preview?.preparation).toEqual(supported
      ? { phase: 'addon_start_wait', state: 'active', started_at_unix: 123 } : null)
  })

  it('sorts and filters Keeper Roster across Companies, Attention, and 24h Wall modes', () => {
    const items = [
      makeRosterKeeper({ name: 'zeta-worker', group: 'zeta', turns_24h: 10, health: 'healthy' }),
      makeRosterKeeper({ name: 'alpha-reviewer', group: 'alpha', turns_24h: 95, health: 'healthy' }),
      makeRosterKeeper({
        name: 'beta-fault', group: 'beta', turns_24h: 3, health: 'failing',
        attention: { state: 'blocked', summary: '429' }, runtime_blocker_summary: '429',
      }),
    ]

    expect(filterAndSortRoster(items, 'companies', '').map((k) => k.name)).toEqual([
      'alpha-reviewer',
      'beta-fault',
      'zeta-worker',
    ])
    expect(filterAndSortRoster(items, 'attention', '')[0]!.name).toBe('beta-fault')
    expect(filterAndSortRoster(items, 'wall24h', '')[0]!.name).toBe('alpha-reviewer')
    expect(filterAndSortRoster(items, 'companies', 'fault').map((k) => k.name)).toEqual(['beta-fault'])

    expect(formatObserved(observeRosterContextPct(makeRosterKeeper({ context_ratio: 0 })), (v) => `${v}%`)).toBe('0%')
    expect(formatObserved(observeRosterContextPct(makeRosterKeeper({ context_ratio: null })), (v) => `${v}%`)).toBe('없음')
  })

  it('reads only the changed Keeper source, coalesces a burst, and reconciles a removed row', async () => {
    const alpha = makeRosterKeeper({ name: 'alpha' })
    const beta = makeRosterKeeper({ name: 'beta' })
    let rows = [alpha, beta]
    let scope = 'workspace-a'
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let release!: () => void
    const holdRow = new Promise<void>(resolve => { release = resolve })
    const requests: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const url = new URL(rawUrl, 'http://localhost')
      if (url.pathname === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }), { headers: observerHeaders })
      }
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        const vars = parseKeepersGqlVariables(rawUrl, init)
        const name = typeof vars.name === 'string' ? vars.name : null
        requests.push(name ?? (vars.fresh === true ? 'fresh listing' : 'listing'))
        if (name) await holdRow
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: scope, keepers: name ? rows.filter(row => row.name === name) : rows }))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        requests.push('turns')
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return Response.json({ keepers: [], rows: [], operations: [], messages: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="alpha" entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const emit = (...events: { type: string; name: string }[]) => observer.enqueue(new TextEncoder().encode(
      events.map(event => `data: ${JSON.stringify(event)}\n\n`).join(''),
    ))
    try {
      const heading = () => view.container.querySelector('.kp-hero-name')?.textContent
      await waitFor(() => expect(heading()).toBe('alpha'))
      requests.length = 0
      const rowChange = { type: 'keeper_row_changed', name: 'alpha' }
      emit(rowChange, rowChange)
      await waitFor(() => expect(requests).toEqual(['alpha']))
      emit({ type: 'keeper_waiting_inventory_changed', name: 'beta' })
      await waitFor(() => expect(requests).toEqual(['alpha', 'turns']))
      rows = [{ ...alpha, health: 'refreshed' }, beta]
      release()
      await waitFor(() => expect(view.container.querySelector('.kp-hero')?.textContent).toContain('refreshed'))
      expect(requests).toEqual(['alpha', 'turns'])

      requests.length = 0
      emit(rowChange, { type: 'keeper_row_changed', name: 'beta' })
      await waitFor(() => expect(requests).toEqual(['fresh listing']))
      await waitFor(() => expect(readKeeperRosterSources().roster).toMatchObject({ kind: 'value', stale: false }))
      // Names overlap after the server replaces its workspace. Throw away the
      // old inventory and join the new full list even when the named row exists.
      scope = 'workspace-b'
      rows = [{ ...alpha, health: 'replacement' }, makeRosterKeeper({ name: 'gamma' })]
      requests.length = 0
      emit(rowChange)
      await waitFor(() => expect(view.container.querySelector('.kp-hero')?.textContent).toContain('replacement'))
      await waitFor(() => expect([...requests].sort()).toEqual(['alpha', 'fresh listing', 'turns']))
      rows = [beta]
      requests.length = 0
      emit(rowChange)
      await waitFor(() => expect(heading()).toBeUndefined())
      await waitFor(() => expect([...requests].sort()).toEqual(['alpha', 'fresh listing', 'turns']))
    } finally {
      release()
      await finishObserver(observer, stream)
    }
  })

  it.each(['workspace', 'Candle access'])('recovers a shared row read across remount after %s changes', async (change) => {
    let workspace = 'a'
    let admin = true
    let release!: () => void
    const holdRow = new Promise<void>(resolve => { release = resolve })
    let releaseFull!: () => void
    const holdFull = new Promise<void>(resolve => { releaseFull = resolve })
    let observer!: ReadableStreamDefaultController<Uint8Array>
    const requests: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const url = new URL(rawUrl, 'http://localhost')
      if (url.pathname === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }), { headers: observerHeaders })
      }
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        const vars = parseKeepersGqlVariables(rawUrl, init)
        const name = typeof vars.name === 'string' ? vars.name : null
        const fresh = vars.fresh === true
        requests.push(name ?? (fresh ? 'fresh' : 'full'))
        if (name) await holdRow
        if (fresh) await holdFull
        const alpha = makeRosterKeeper({ name: 'alpha', candle_balance_milli: admin ? '12000' : null })
        const beta = makeRosterKeeper({ name: 'beta', candle_balance_milli: admin ? '34000' : null })
        const rows = workspace === 'a' ? [alpha, beta] : [alpha]
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: workspace, ...(admin ? { candle: {} } : {}),
          keepers: name ? rows.filter(row => row.name === name) : rows }))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        requests.push('turns')
        return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: workspace, keepers: [
          { keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: workspace },
        ] }))
      }
      return Response.json({ keepers: [], rows: [], operations: [], messages: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const mount = () => render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="alpha" entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const first = mount()
    try {
      await waitFor(() => expect(first.container.querySelector('.kp-hero-name')?.textContent).toBe('alpha'))
      requests.length = 0
      observer.enqueue(new TextEncoder().encode('data: {"type":"keeper_row_changed","name":"alpha"}\n\n'))
      await waitFor(() => expect(requests).toEqual(['alpha']))
      first.unmount()
      const second = mount()
      await waitFor(() => expect(second.container.querySelector('.kp-hero-name')?.textContent).toBe('alpha'))
      if (change === 'workspace') workspace = 'b'
      else admin = false
      release()
      await waitFor(() => expect(requests).toContain('fresh'))
      expect(readKeeperRosterSources().roster.kind).not.toBe('value')
      releaseFull()
      await waitFor(() => {
        const { roster, turns } = readKeeperRosterSources()
        expect(roster.kind === 'value' && roster.data.observerInstance).toBe(workspace)
        expect(roster.kind === 'value' && roster.data.hasCandleProjection).toBe(admin)
        expect(roster.kind === 'value' && roster.data.rows.map(row => row.candle_balance_milli)).toEqual(
          admin ? ['12000'] : [null, null])
        expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe(workspace)
      })
      expect(requests.filter(request => request === 'fresh')).toHaveLength(1)
    } finally {
      release()
      releaseFull()
      await finishObserver(observer, stream)
    }
  })

  it('settles the newest workspace observed while the replacement listing is still pending', async () => {
    let workspace = 'A'
    let release!: () => void
    const secondListing = new Promise<void>(resolve => { release = resolve })
    const requests: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const listing = isKeepersRosterGqlUrl(String(input), init)
      const instance = workspace
      requests.push((listing ? 'listing ' : 'turns ') + instance)
      if (listing && instance === 'B') await secondListing
      return Response.json(listing
        ? makeKeepersRosterGqlEnvelope({ observer_instance_id: instance, keepers: [makeRosterKeeper({ name: 'alpha', runtime_id: instance })] })
        : makeKeepersTurnsGqlEnvelope({ observer_instance_id: instance, keepers: [{ keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: instance }] }))
    }))
    await loadKeeperRoster('manual')
    workspace = 'B'
    const recovering = loadKeeperRosterSource('turns', 'manual')
    try {
      await waitFor(() => expect(requests).toContain('listing B'))
      workspace = 'C'
      await loadKeeperRosterSource('turns', 'manual')
      expect(readKeeperRosterSources().roster.kind).not.toBe('value')
    } finally {
      release()
      await recovering
    }
    const { roster, turns } = readKeeperRosterSources()
    expect(roster.kind === 'value' && roster.data.observerInstance).toBe('C')
    expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe('C')
    expect(requests).toEqual(['listing A', 'turns A', 'turns B', 'listing B', 'turns C', 'listing C'])
  })

  it('drops a previous workspace roster when a concurrent refresh fails', async () => {
    let workspace = 'old'
    let listingReads = 0
    let turnReads = 0
    let release!: () => void
    const pendingListing = new Promise<void>(resolve => { release = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isKeepersRosterGqlUrl(String(input), init)) {
        listingReads += 1
        if (workspace === 'old') {
          return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: workspace, candle: {},
            keepers: [makeRosterKeeper({ name: 'previous' })] }))
        }
        if (listingReads === 2) await pendingListing
        return Response.json({ error: 'storage unavailable' }, { status: 503 })
      }
      turnReads += 1
      return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: workspace, keepers: [] }))
    }))

    await loadKeeperRoster('manual')
    workspace = 'new'
    const refresh = loadKeeperRoster('manual')
    try {
      await waitFor(() => expect(turnReads).toBe(2))
    } finally {
      release()
      await refresh
    }

    expect(readKeeperRosterSources().roster.kind).toBe('failed')
  })

  it('keeps a newer workspace roster when a previous workspace turn read settles late', async () => {
    let listingReads = 0
    let release!: () => void
    const previousTurns = new Promise<void>(resolve => { release = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isKeepersRosterGqlUrl(String(input), init)) {
        listingReads += 1
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: 'new',
          keepers: [makeRosterKeeper({ name: 'current' })] }))
      }
      await previousTurns
      return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: 'old', keepers: [] }))
    }))

    const turns = loadKeeperRosterSource('turns', 'manual')
    try {
      await loadKeeperRosterSource('listing', 'manual')
    } finally {
      release()
      await turns
    }

    const roster = readKeeperRosterSources().roster
    expect(roster.kind === 'value' && roster.data.observerInstance).toBe('new')
    expect(listingReads).toBe(1)
  })

  it.each([
    ['listing', 200], ['turns', 200], ['listing', 503], ['turns', 503],
  ] as const)('hides the late old %s on first mount and settles a %i recovery', async (older, status) => {
    const other = older === 'listing' ? 'turns' : 'listing'
    let workspace = 'old'
    const requests = { listing: 0, turns: 0 }
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const source = isKeepersRosterGqlUrl(String(input), init) ? 'listing' : 'turns'
      const instance = workspace
      requests[source] += 1
      if (source === older && requests[source] === 1) await held
      if (source === older && requests[source] === 2 && status === 503) return Response.json({}, { status })
      return Response.json(source === 'listing'
        ? makeKeepersRosterGqlEnvelope({ observer_instance_id: instance, keepers: [makeRosterKeeper({ name: 'alpha', runtime_id: instance })] })
        : makeKeepersTurnsGqlEnvelope({ observer_instance_id: instance, keepers: [{ keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: instance }] }))
    }))
    const presented = new Set<string | null>()
    const dispose = effect(() => {
      const { roster, turns } = readKeeperRosterSources()
      if (roster.kind === 'value') presented.add(roster.data.rows[0]!.runtime_id)
      if (turns.kind === 'value') presented.add(turns.data.get('alpha')!.chat_control_token!)
    })
    const oldRead = loadKeeperRosterSource(older, 'manual')
    try {
      await waitFor(() => expect(requests[older]).toBe(1))
      workspace = 'new'
      await loadKeeperRosterSource(other, 'manual')
    } finally {
      release()
      try { await oldRead } finally { dispose() }
    }
    const { roster, turns } = readKeeperRosterSources()
    expect(presented.has('old')).toBe(false)
    if (status === 503) {
      expect((older === 'listing' ? roster : turns).kind).toBe('failed')
    } else {
      expect(roster.kind === 'value' && roster.data.observerInstance).toBe('new')
      expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe('new')
    }
    expect(requests).toEqual({ [older]: 2, [other]: 1 })
  })

  it.each([
    { delayed: 'listing', previousOwner: 'listing', wantedTurnReads: 1 },
    { delayed: 'listing', previousOwner: 'turns', wantedTurnReads: 2 },
    { delayed: 'turns', previousOwner: 'turns', wantedTurnReads: 2 },
  ])('reconciles first roster reads with delayed $delayed and old $previousOwner', async ({
    delayed, previousOwner, wantedTurnReads,
  }) => {
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    let listingReads = 0
    let turnReads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isKeepersRosterGqlUrl(String(input), init)) {
        const initial = ++listingReads === 1
        const scope = initial && previousOwner === 'listing' ? 'old' : 'new'
        if (initial && delayed === 'listing') await held
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: scope, keepers: [makeRosterKeeper({ name: 'alpha', runtime_id: scope })] }))
      }
      const initial = ++turnReads === 1
      const scope = initial && previousOwner === 'turns' ? 'old' : 'new'
      if (initial && delayed === 'turns') await held
      return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: scope, keepers: [
        { keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: scope },
      ] }))
    }))
    const read = loadKeeperRoster('manual')
    try {
      const settled = delayed === 'listing' ? keeperRosterSources.turns : keeperRosterSources.listing
      await waitFor(() => expect(resourceCache.peek(settled)?.kind).toBe('value'))
      expect(readKeeperRosterSources().turns.kind).not.toBe('value')
      release()
      await read
      const { roster, turns } = readKeeperRosterSources()
      expect(roster.kind === 'value' && roster.data.rows[0]?.runtime_id).toBe('new')
      expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe('new')
      expect(listingReads).toBe(2)
      expect(turnReads).toBe(wantedTurnReads)
    } finally {
      release()
    }
  })

  it.each(['listing', 'third'])('stops when recovery reports %s and the turns owner disagrees', async confirmed => {
    let listingReads = 0
    let turnReads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const listing = isKeepersRosterGqlUrl(String(input), init)
      if (listing) {
        const scope = ++listingReads === 1 ? 'listing' : confirmed
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: scope, keepers: [makeRosterKeeper({ name: 'alpha' })] }))
      }
      turnReads += 1
      return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: 'turns', keepers: [
        { keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: 'foreign' },
      ] }))
    }))
    await loadKeeperRoster('manual')
    const { roster, turns } = readKeeperRosterSources()
    expect(roster.kind).toBe(confirmed === 'listing' ? 'value' : 'failed')
    expect(turns.kind).not.toBe('value')
    expect(listingReads).toBe(2)
    expect(turnReads).toBe(confirmed === 'listing' ? 2 : 1)
  })

  it('keeps the same observed turn working during a background reread', async () => {
    const keeper = makeRosterKeeper()
    const turn = {
      keeper_name: keeper.name,
      status: 'ok',
      turn: { owner_key: 'active-turn', lane: 'chat', started_at_unix: Date.now() / 1000 - 25 },
    }
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let releaseTurns!: () => void
    let refreshStarted!: () => void
    const delayedTurns = new Promise<void>(resolve => { releaseTurns = resolve })
    const started = new Promise<void>(resolve => { refreshStarted = resolve })
    let refresh = false
    let running = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }),
          { headers: observerHeaders })
      }
      if (isKeepersRosterGqlUrl(url)) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      if (isKeepersTurnsGqlUrl(url)) {
        if (refresh) {
          refreshStarted()
          await delayedTurns
        }
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [running ? turn : { ...turn, turn: null }] }))
      }
      return Response.json({ operations: [], messages: [], rows: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const status = () => view.container.querySelector('.kp-turn-progress-active strong')?.textContent
    await waitFor(() => expect(status()).toBe('작업 중'))

    refresh = true
    let read!: Promise<void>
    try {
      await act(async () => {
        read = loadKeeperRoster('sse')
        await started
      })
      expect(status()).toBe('작업 중')
    } finally {
      await act(async () => {
        releaseTurns()
        await read
      })
    }

    await waitFor(() => expect(status()).toBe('작업 중'))
    await finishObserver(observer, stream)
    await waitFor(() => expect(status()).toBe('마지막 확인'))
    running = false
    await act(async () => { await loadKeeperRoster('sse') })
    await waitFor(() => expect(status()).toBeUndefined())
  })

  it.each([false, true])('handles a superseded turn read (selected Keeper changed: %s)', async selectedChanged => {
    const keeper = makeRosterKeeper()
    const turn = {
      keeper_name: keeper.name,
      status: 'ok',
      turn: { owner_key: 'active-turn', lane: 'chat', started_at_unix: Date.now() / 1000 - 25 },
    }
    let observer!: ReadableStreamDefaultController<Uint8Array>
    const reads = [0, 1].map(() => {
      let release!: () => void
      const promise = new Promise<void>(resolve => { release = resolve })
      return { promise, release }
    })
    let turnReads = 0
    let receivedChanges = 0
    const unsubscribe = subscribeObserverFrames(frame => {
      if (frame.raw.includes('keeper_turn_changed')) receivedChanges += 1
    })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }),
          { headers: observerHeaders })
      }
      if (isKeepersRosterGqlUrl(url)) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      if (isKeepersTurnsGqlUrl(url)) {
        const read = reads[turnReads - 1]
        turnReads += 1
        if (read) await read.promise
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [turn] }))
      }
      return Response.json({ operations: [], messages: [], rows: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const status = () => view.container.querySelector('.kp-turn-progress-active strong')?.textContent
    const change = (name: string) => observer.enqueue(new TextEncoder().encode(
      `data: ${JSON.stringify({ type: 'keeper_turn_changed', name })}\n\n`,
    ))
    try {
      await waitFor(() => expect(status()).toBe('작업 중'))
      change('another-keeper')
      await waitFor(() => expect(turnReads).toBe(2))
      const initialObservation = readKeeperRosterSources().turns
      change(selectedChanged ? keeper.name : 'another-keeper')
      await waitFor(() => expect(receivedChanges).toBe(2))
      if (selectedChanged) await waitFor(() => expect(status()).toBe('마지막 확인'))
      reads[0]!.release()
      await waitFor(() => {
        const turnObservation = readKeeperRosterSources().turns
        expect(turnObservation.kind === 'value' && turnObservation.stale).toBe(true)
        expect(turnObservation).not.toBe(initialObservation)
        expect(status()).toBe(selectedChanged ? '마지막 확인' : '작업 중')
      })
      await waitFor(() => expect(turnReads).toBe(3))
      expect(status()).toBe(selectedChanged ? '마지막 확인' : '작업 중')
      reads[1]!.release()
      await waitFor(() => {
        const turnObservation = readKeeperRosterSources().turns
        expect(turnObservation.kind === 'value' && !turnObservation.stale).toBe(true)
        expect(status()).toBe('작업 중')
      })
    } finally {
      reads.forEach(read => read.release())
      unsubscribe()
      await finishObserver(observer, stream)
    }
  })

  it('recovers a named Keeper directly from a failed roster read', async () => {
    const keeper = makeRosterKeeper()
    let unavailable = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (isKeepersRosterGqlUrl(String(input))) {
        return unavailable ? Response.json({ error: { message: 'Roster is offline' } }, { status: 503 })
          : Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      }
      if (isKeepersTurnsGqlUrl(String(input))) {
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const stage = view.container.querySelector<HTMLElement>('.kp-stage')!
    await waitFor(() => expect(stage.querySelector('[role="alert"]')?.textContent).toContain('Roster is offline'))

    unavailable = false
    const retry = stage.querySelector<HTMLButtonElement>('button')!
    retry.focus()
    fireEvent.click(retry)
    await waitFor(() => expect(stage.querySelector('.kp-textarea')).not.toBeNull())
    expect(document.activeElement).toBe(stage)
  })

  it('keeps Keeper creation available and returns focus to details when the roster is hidden', async () => {
    const keeper = makeRosterKeeper()
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (isKeepersRosterGqlUrl(String(input))) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      if (isKeepersTurnsGqlUrl(String(input))) return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const opener = view.getByRole('button', { name: 'Keeper 만들기' })
    opener.focus()
    fireEvent.click(opener)
    const dialog = await view.findByRole('dialog', { name: '새 Keeper 만들기' })
    expect(dialog.closest('.kp-roster')).toBeNull()
    expect(dialog.closest('[data-keeper-pane="detail"]')).not.toBeNull()
    const name = within(dialog).getByRole('textbox', { name: '이름' })
    await waitFor(() => expect(document.activeElement).toBe(name))

    // The mobile media query hides the opener while the dialog stays mounted.
    vi.spyOn(opener, 'getClientRects').mockReturnValue(document.createElement('div').getClientRects())
    vi.spyOn(opener, 'focus').mockImplementation(() => {})
    fireEvent.keyDown(name, { key: 'Escape' })
    await waitFor(() => expect(view.queryByRole('dialog', { name: '새 Keeper 만들기' })).toBeNull())
    expect(document.activeElement).toBe(view.getByRole('region', { name: 'Keeper 작업 공간' }))
  })

  // #55067: a turn that has waited 9.9 hours read the same as one that just
  // began until the roster row carried its elapsed time.
  it('shows a running turn\'s elapsed time on its roster row', () => {
    const observedAt = 1_795_743_000_000
    const keeper = makeRosterKeeper({
      active_turn: { lane: 'autonomous', started_at_unix: (observedAt - 35_602_000) / 1000 },
    })
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(observedAt)
    const row = (turnsObservation: { observedAt: number } | null) => {
      const view = render(
        html`<${KeeperRoster} roster=${observedValue([keeper])} turnsObservation=${turnsObservation} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`,
      )
      const text = view.container.querySelector('[data-keeper="code-reviewer-sister"]')?.textContent ?? ''
      view.unmount()
      return text
    }
    expect(row({ observedAt })).toContain('9h 53m')
    expect(row(null)).not.toContain('9h 53m')
    vi.useRealTimers()
  })

  it('reads a Keeper declared but never started apart from a runtime row and refuses a requirement it does not know', () => {
    const items = keeperRosterRows([
      { name: 'alpha', status: 'running', phase: 'running', health: 'healthy' },
      {
        name: 'imp', runtime_class: 'keeper', status: 'unbooted', phase: 'offline', registered: false,
        keepalive_running: false, declaration_only: true, group: 'ops',
        preparation_requirements: ['runtime_check_required', 'sandbox_check_required'],
      },
    ])
    expect(items.map((item) => [item.name, item.declaration])).toEqual([
      ['alpha', null],
      ['imp', { requirements: ['runtime_check_required', 'sandbox_check_required'] }],
    ])
    expect(items[1]?.group).toBe('ops')
    expect(() => keeperRosterRows([{ name: 'imp', declaration_only: true, preparation_requirements: ['pray'] }])).toThrow('PRAY')
  })

  it('reads configured Keeper groups and unassigned rows without inventing a group name', () => {
    const items = keeperRosterRows([
      { name: 'named-general', group: 'General' },
      { name: 'named-ungrouped', group: 'ungrouped' },
      { name: 'unassigned', group: null },
    ])
    expect(items.map((item) => item.group)).toEqual(['General', 'ungrouped', null])
  })
})
