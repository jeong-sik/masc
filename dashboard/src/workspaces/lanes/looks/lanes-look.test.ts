// @vitest-environment happy-dom
/** Choosing a look on the Lanes screen, and what it shows when that look cannot be drawn. */

import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../../core/auth'
import { markStreamGap, resetObserverStateForTests } from '../../../core/observer'
import { resetRelayEnvironmentForTest } from '../../../core/relay-environment'
import { resourceCache } from '../../../core/resource-cache'
import { nowMs1sSignal } from '../../../lib/now-signal'
import { resetUserPrefs, updateUserPrefs, userPrefs } from '../../../lib/user-prefs'
import { navigate, resetRouterForTests } from '../../../routes/router'
import { resetShellStateForTests, screenShortSide, viewportHeight, viewportWidth } from '../../../shell/shell-state'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { graphqlOperation } from '../../../test-support/graphql-request'
import { assignedGoalTasks } from '../../../test-support/lanes-task-goals'
import {
  isKeepersRosterGqlUrl, isKeepersTurnsGqlUrl, makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope,
} from '../../../test-support/keepers-graphql'
import { routed } from '../../../test-support/routed-screen'
import { loadKeeperRosterSource, readKeeperRosterSources } from '../../keepers/keeper-roster-read'
import { loadTaskSources } from '../../work/task-sources'
import { WorkflowsTab } from '../workflows-tab'
import { resetWorkflowsTabReadsForTest } from '../workflows-tab-reads'
import { NoGpu, type LookModule, type LookStage } from '../../../flow-views/look'
import { HALF_HOUR_SEC, turnSeconds } from '../../../flow-views/scene'
import { desk, DRAFT, FILED, flow, inbox, line } from './lane-desk.test-fixture'
import './look-card-ask'

const made = vi.hoisted(() => ({ load: null as null | (() => Promise<unknown>) }))
vi.mock('../../../flow-views/catalogue', async () => {
  const { LANES_LOOK_PREFS } = await import('../../../lib/user-prefs')
  const look = { name: '시험', order: { label: '설정 순서', compare: () => 0 }, ground: 'black', ink: 'white', accent: 'gold', small: '/test-picture.webp', load: () => made.load?.() }
  return { LOOKS: Object.fromEntries(LANES_LOOK_PREFS.filter((id) => id !== 'list').map((id) => [id, look])) }
})

const drawn: LookStage[] = []
const draws = async (): Promise<LookModule> => ({
  css: '', fonts: [], mount: (stage) => { drawn.push(stage); return { draw: () => false, box: () => null } },
})
const json = (body: unknown) => new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })

let rosterStatus: number | Promise<number> = 200
let turns: readonly Record<string, unknown>[] = []
let goals: readonly Record<string, unknown>[] = []
let assignments: Readonly<Record<string, string>> | null = null
const picker = () => screen.findByTestId('lanes-look-glass')

describe('a look on the Lanes screen', () => {
  beforeEach(() => {
    drawn.length = 0
    rosterStatus = 200
    turns = []
    goals = []
    assignments = null
    made.load = draws
    localStorage.clear()
    resetUserPrefs()
    resetAuthStateForTests()
    resetRouterForTests()
    resetShellStateForTests()
    screenShortSide.value = 1080
    viewportWidth.value = 1440
    viewportHeight.value = 900
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    sessionEpoch.value += 1
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (isKeepersRosterGqlUrl(url, init)) {
        const status = await rosterStatus
        if (status !== 200) return new Response('down', { status })
        return json(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'ada', keepalive_running: true, status: 'idle', phase: 'idle' }] }))
      }
      if (isKeepersTurnsGqlUrl(url, init)) return json(makeKeepersTurnsGqlEnvelope({ keepers: turns }))
      const operation = graphqlOperation(url, init)
      if (operation === 'TaskSourcesExecutionQuery' && assignments !== null) return json(assignedGoalTasks(assignments))
      if (operation === 'WorkflowsTabQuery') return json({ data: { planning: { __typename: 'PlanningSnapshot', goals } } })
      return new Response('down', { status: 502 })
    })
  })
  afterEach(() => {
    cleanup()
    resetObserverStateForTests()
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    resetUserPrefs()
    resetShellStateForTests()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    nowMs1sSignal.value = Date.now()
  })

  const mount = () => act(async () => {
    render(routed(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => navigate(path), onInspect: vi.fn() }))
  })
  const chooseIt = async () => { const button = await picker(); await act(async () => { fireEvent.click(button) }) }

  const pictureDesk = () => desk([
    flow('press', [line('press-a', DRAFT, inbox('ada'), { whenFilter: 'goal:g-1' })]),
    flow('news', [line('news-a', FILED, inbox('ada'))]),
  ])
  const renderPicture = (room: ReturnType<typeof pictureDesk>) => {
    updateUserPrefs({ lanesLook: 'glass' })
    const first = drawn.length
    render(routed(WorkflowsTab, { subroute: 'workflows', onNavigate: navigate, onInspect: vi.fn(), patchbayTransport: room.transport }))
    return () => drawn[first]
  }
  const openPicture = async (room: ReturnType<typeof pictureDesk>) => {
    const current = renderPicture(room)
    await waitFor(() => expect(current()?.scene.value.flows).toBeInstanceOf(Array))
    const stage = current()!
    const ids = () => stage.scene.value.flows?.map(f => f.id)
    const card = (id: string) => act(() => stage.hand.open({ kind: 'flow', id }))
    return { stage, ids, card }
  }

  it('filters from a card without changing a patch, restores by reader and workspace, and resets an empty picture', async () => {
    const room = pictureDesk()
    try {
      const first = await openPicture(room)
      const reads = room.loadSnapshot.mock.calls.length
      first.card('press')
      fireEvent.click(await screen.findByRole('button', { name: '이것만 보기' }))
      await waitFor(() => expect(first.ids()).toEqual(['press']))
      expect(first.stage.hand.edits).toBeUndefined()
      expect(screen.queryByRole('dialog')).toBeNull()
      first.card('press')
      fireEvent.click(await screen.findByRole('button', { name: '숨기기' }))
      await waitFor(() => expect(first.ids()).toEqual(['news']))
      expect(room.loadSnapshot.mock.calls.length).toBe(reads)
      cleanup()
      for (const other of [{ accountId: 'other' }, { workspaceId: 'other' }]) {
        authSession.value = makeSignedInSession(other)
        const next = await openPicture(room)
        expect(new Set(next.ids())).toEqual(new Set(['news', 'press']))
        cleanup()
      }
      authSession.value = makeSignedInSession({ role: 'admin' })
      const back = await openPicture(room)
      expect(back.ids()).toEqual(['news'])
      back.card('news')
      fireEvent.click(await screen.findByRole('button', { name: '숨기기' }))
      await waitFor(() => expect(back.ids()).toEqual([]))
      fireEvent.click(screen.getByRole('button', { name: '전체 보기' }))
      await waitFor(() => expect(new Set(back.ids())).toEqual(new Set(['press', 'news'])))
      expect(back.stage.hand.edits).toBeDefined()
      expect(room.savePatch).not.toHaveBeenCalled()
      expect(room.deletePatch).not.toHaveBeenCalled()
    } finally { room.leave() }
  })

  it('searches Goal titles, inverts the selection, and composes it with Keeper activity in the same mounted picture', async () => {
    const room = pictureDesk()
    goals = [{ id: 'gid', goalId: 'g-1', title: '원고 검토', phase: { kind: 'EXECUTING', resumePhase: null } }]
    try {
      const { ids, stage } = await openPicture(room)
      const trigger = screen.getByTestId('lanes-look-filter')
      fireEvent.click(trigger)
      const menu = within(await screen.findByRole('dialog'))
      fireEvent.click(menu.getByRole('button', { name: 'Goal' }))
      fireEvent.input(menu.getByRole('searchbox'), { target: { value: '원고' } })
      fireEvent.click(await menu.findByRole('checkbox', { name: /원고 검토/ }))
      await waitFor(() => expect(ids()).toEqual(['news']))
      fireEvent.click(menu.getByRole('button', { name: '선택만 보기' }))
      await waitFor(() => expect(ids()).toEqual(['press']))
      fireEvent.click(menu.getByRole('button', { name: 'Keeper' }))
      fireEvent.click(menu.getByRole('checkbox', { name: 'ada' }))
      fireEvent.click(menu.getByRole('checkbox', { name: '작업 중인 Keeper만' }))
      await waitFor(() => expect(stage.scene.value.keepers).toEqual([]))
      expect(ids()).toEqual([])
      turns = [{ keeper_name: 'ada', status: 'ok', turn: { lane: 'chat_operation', owner_key: 'owner-ada', started_at_unix: Date.now() / 1000 } }]
      await act(async () => { await loadKeeperRosterSource('turns', 'manual') })
      await waitFor(() => expect(ids()).toEqual(['press']))
      fireEvent.keyDown(menu.getByRole('searchbox'), { key: 'Escape' })
      expect(document.activeElement).toBe(trigger)
      fireEvent.click(screen.getByRole('button', { name: '그림 필터 초기화' }))
      await waitFor(() => expect(new Set(ids())).toEqual(new Set(['press', 'news'])))
      expect(document.activeElement).toBe(trigger)
      expect(drawn.at(-1)).toBe(stage)
      expect(room.savePatch).not.toHaveBeenCalled()
    } finally { room.leave() }
  })

  it('offers task-only Goals for listed Keepers and lets the reader clear a selection after reassignment', async () => {
    const room = pictureDesk()
    assignments = { draft: 'ada', archived: 'former', 'g-1': 'former' }
    try {
      const { stage, ids } = await openPicture(room)
      fireEvent.click(screen.getByTestId('lanes-look-filter'))
      const menu = within(await screen.findByRole('dialog'))
      fireEvent.click(menu.getByRole('button', { name: 'Goal' }))
      const draft = await menu.findByRole('checkbox', { name: 'draft' })
      expect(menu.queryByRole('checkbox', { name: 'archived' })).toBeNull()
      // A cable still carries g-1, independent of the task holder.
      expect(menu.getByRole('checkbox', { name: 'g-1' })).toBeTruthy()
      fireEvent.click(menu.getByRole('button', { name: '선택만 보기' }))
      fireEvent.click(draft)
      await waitFor(() => expect(ids()).toEqual([]))
      expect(stage.scene.value.keepers.map(k => k.name)).toEqual(['ada'])
      assignments = { ...assignments, draft: 'former' }
      await act(async () => { await loadTaskSources('manual') })
      await waitFor(() => expect(stage.scene.value.keepers).toEqual([]))
      fireEvent.click(menu.getByRole('checkbox', { name: /draft/, checked: true }))
      await waitFor(() => expect(new Set(ids())).toEqual(new Set(['press', 'news'])))
      expect(menu.queryByRole('checkbox', { name: /draft/ })).toBeNull()
      expect(room.savePatch).not.toHaveBeenCalled()
    } finally { room.leave() }
  })

  it('keeps focus in the menu when removing a saved selection that is no longer on the server', async () => {
    const room = pictureDesk()
    try {
      const first = await openPicture(room)
      first.card('press')
      fireEvent.click(await screen.findByRole('button', { name: '이것만 보기' }))
      await waitFor(() => expect(first.ids()).toEqual(['press']))
      cleanup()
      room.stored.delete('press')
      const next = await openPicture(room)
      expect(next.ids()).toEqual([])
      fireEvent.click(screen.getByTestId('lanes-look-filter'))
      const menu = within(await screen.findByRole('dialog'))
      const absent = menu.getByRole('checkbox', { name: /press/ })
      act(() => absent.focus())
      fireEvent.click(absent)
      await waitFor(() => expect(next.ids()).toEqual(['news']))
      expect(absent.isConnected).toBe(false)
      expect(document.activeElement).toBe(menu.getByRole('searchbox'))
      expect(next.stage.hand.edits).toBeDefined()
      expect(room.savePatch).not.toHaveBeenCalled()
    } finally { room.leave() }
  })

  it('lets the reader leave a saved flow focus and see the roster even if the first patch read fails', async () => {
    const room = pictureDesk()
    try {
      const first = await openPicture(room)
      first.card('press')
      fireEvent.click(await screen.findByRole('button', { name: '이것만 보기' }))
      await waitFor(() => expect(first.ids()).toEqual(['press']))
      cleanup()
      room.loadSnapshot.mockResolvedValue({ ok: false, error: {
        kind: 'server', status: 502, code: null, message: 'patches unavailable', retryable: true,
      } })
      const current = renderPicture(room)
      await waitFor(() => expect(screen.getByTestId('lanes-look-line').title).toContain('patches unavailable'))
      const reset = await screen.findByRole('button', { name: '전체 보기' })
      const scene = () => current()?.scene.value
      await waitFor(() => expect(scene()?.keepers).toEqual([]))
      fireEvent.click(reset)
      await waitFor(() => expect(scene()?.keepers.map(k => k.name)).toEqual(['ada']))
      expect(scene()?.flows).toBeNull()
      expect(room.savePatch).not.toHaveBeenCalled()
    } finally { room.leave() }
  })

  it('keeps a read-only picture usable when the saved filter is corrupt and storage refuses another write', async () => {
    authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
    const room = pictureDesk()
    const storage = window.localStorage
    const damaged = vi.fn(() => '{"working":true}')
    const denied = vi.fn((_selection: unknown) => { throw new DOMException('full', 'QuotaExceededError') })
    // The test window can supply a standalone storage object with its own methods.
    const access = vi.spyOn(window, 'localStorage', 'get').mockReturnValue({
      getItem: key => key.startsWith('dashboard:lanes-filters:') ? damaged() : storage.getItem(key),
      setItem: (key, value) => {
        if (key.startsWith('dashboard:lanes-filters:')) denied(JSON.parse(value))
        else storage.setItem(key, value)
      },
      removeItem: key => storage.removeItem(key),
      clear: () => storage.clear(),
      key: index => storage.key(index),
      get length() { return storage.length },
    })
    try {
      const { card, ids, stage } = await openPicture(room)
      const trigger = screen.getByTestId('lanes-look-filter')
      const warning = () => trigger.closest('.lk-filter-bar')?.querySelector('[role="status"]')
      expect(damaged).toHaveBeenCalled()
      expect(new Set(ids())).toEqual(new Set(['press', 'news']))
      expect(stage.hand.edits).toBeUndefined()
      expect(warning()).toBeTruthy()
      fireEvent.click(trigger)
      fireEvent.click(await screen.findByRole('button', { name: '전체 초기화' }))
      await waitFor(() => expect(warning()).toBeNull())
      card('press')
      fireEvent.click(await screen.findByRole('button', { name: '숨기기' }))
      await waitFor(() => expect(ids()).toEqual(['news']))
      expect(denied).toHaveBeenCalledWith(expect.objectContaining({ flows: { mode: 'hide', ids: ['press'] } }))
      expect(warning()).toBeTruthy()
      expect(room.savePatch).not.toHaveBeenCalled()
    } finally { access.mockRestore(); room.leave() }
  })

  it('starts on the list and draws the first picture only when the reader asks for it', async () => {
    await mount()
    const list = await screen.findByTestId('lanes-view-flows')
    expect(list.getAttribute('aria-pressed')).toBe('true')
    expect(screen.queryByTestId('lanes-look')).toBeNull()
    expect(userPrefs.value.lanesLook).toBe('list')
    await chooseIt()
    await waitFor(() => expect(drawn[0]?.scene.value.keepers.map(k => k.name)).toEqual(['ada']))
    expect(list.getAttribute('aria-pressed')).toBe('false')
    expect(userPrefs.value.lanesLook).toBe('glass')
  })

  it('draws the chosen look at once, keeps the choice, and goes back to the list', async () => {
    updateUserPrefs({ lanesLook: 'list' })
    await mount()
    expect(screen.queryByTestId('lanes-look')).toBeNull()
    await chooseIt()
    await waitFor(() => expect(drawn).toHaveLength(1))
    expect(userPrefs.value.lanesLook).toBe('glass')
    expect(drawn[0]?.scene.value.keepers.map(({ name }) => name)).toEqual(['ada'])

    await act(async () => { fireEvent.click(screen.getByTestId('lanes-view-flows')) })
    expect(screen.queryByTestId('lanes-look')).toBeNull()
    expect(drawn[0]?.signal.aborted).toBe(true)
    expect(userPrefs.value.lanesLook).toBe('list')
  })

  it('opens a quiet picture directly from the list with no intermediate renderer or preference change', async () => {
    updateUserPrefs({ lanesLook: 'list' })
    await mount()
    const arrow = await screen.findByRole('button', { name: '그림 선택' })
    await act(async () => { fireEvent.click(arrow) })
    const picture = await screen.findByTestId('lanes-look-quiet')
    expect(userPrefs.value.lanesLook).toBe('list')
    expect(drawn).toHaveLength(0)
    await act(async () => { fireEvent.click(picture) })
    await waitFor(() => expect(drawn).toHaveLength(1))
    expect(userPrefs.value.lanesLook).toBe('quiet')
    expect(screen.queryByRole('group', { name: '모습' })).toBeNull()
    expect(document.activeElement).toBe(screen.getByTestId('lanes-looks'))
  })

  it('keeps wired Goals usable through a pending and failed first roster read and adds task choices on recovery', async () => {
    const room = pictureDesk()
    assignments = { draft: 'ada' }
    let finish!: (status: number) => void
    rosterStatus = new Promise<number>(resolve => { finish = resolve })
    try {
      const current = renderPicture(room)
      fireEvent.click(await screen.findByTestId('lanes-look-filter'))
      const menu = within(await screen.findByRole('dialog'))
      fireEvent.click(menu.getByRole('button', { name: 'Goal' }))
      await menu.findByText(/Keeper 목록.*불러오는 중/)
      fireEvent.click(await menu.findByRole('checkbox', { name: 'g-1' }))
      await act(async () => { finish(500) })
      await menu.findByText(/Keeper 목록.*읽지 못해/)
      expect(await screen.findByTestId('lanes-look-line')).toBeTruthy()
      expect(drawn).toHaveLength(0)
      expect(menu.queryByRole('checkbox', { name: 'draft' })).toBeNull()
      rosterStatus = 200
      await act(async () => { await loadKeeperRosterSource('listing', 'manual') })
      await menu.findByRole('checkbox', { name: 'draft' })
      expect(menu.queryByText(/Keeper 목록/)).toBeNull()
      expect(menu.getByRole('checkbox', { name: 'g-1', checked: true })).toBeTruthy()
      await waitFor(() => expect(current()?.scene.value.flows?.map(f => f.id)).toEqual(['news']))
      expect(room.savePatch).not.toHaveBeenCalled()
    } finally { finish(500); room.leave() }
  })

  it('does not read the flows again because the screen was drawn again', async () => {
    updateUserPrefs({ lanesLook: 'glass' })
    await mount()
    await waitFor(() => expect(drawn).toHaveLength(1))
    const reads = () => vi.mocked(globalThis.fetch).mock.calls
      .filter(([input, init]) => graphqlOperation(input, init) === 'PatchbayRelayQuery').length
    const before = reads()
    for (let i = 0; i < 5; i += 1) await act(async () => { updateUserPrefs({ uiScale: 1 + i / 20 }) })
    expect(reads()).toBe(before)
    expect(drawn).toHaveLength(1)
  })

  it('holds only the observed turn through a stream gap until another turn read answers', async () => {
    let wall = Math.floor(Date.now() / 1000)
    vi.spyOn(Date, 'now').mockImplementation(() => wall * 1000)
    const started = wall - 70
    turns = [{ keeper_name: 'ada', status: 'ok', turn: { lane: 'chat_operation', owner_key: 'owner-ada', started_at_unix: started } }]
    updateUserPrefs({ lanesLook: 'glass' })
    await mount()
    const row = () => drawn[0]?.scene.value.keepers[0]
    await waitFor(() => expect(row()?.activity).toBe('turning'))
    const stage = drawn[0]!
    const day = stage.scene.value.dayStartsAt
    const liveTurns = readKeeperRosterSources().turns
    await act(async () => { markStreamGap('observer_disconnected') })
    // The gap notifies the mounted tab to refresh all sources once.
    await waitFor(() => {
      const refreshed = readKeeperRosterSources().turns
      expect(refreshed.kind).toBe('value')
      expect(refreshed).not.toBe(liveTurns)
    })
    await waitFor(() => expect(row()?.turnUntil).toBe(wall))
    const elapsed = () => turnSeconds(row()!, wall)
    expect(elapsed()).toBe(70)

    // Cross a chart bucket with no read. Then refresh the listing alone.
    wall += HALF_HOUR_SEC + 1
    await act(async () => { nowMs1sSignal.value = Date.now() })
    await waitFor(() => expect(stage.scene.value.dayStartsAt).toBeGreaterThan(day))
    expect(row()?.activity).toBe('turning')
    expect(elapsed()).toBe(70)
    const beforeListing = stage.scene.value
    await act(async () => { await loadKeeperRosterSource('listing', 'manual') })
    await waitFor(() => expect(stage.scene.value).not.toBe(beforeListing))
    expect(elapsed()).toBe(70)

    await act(async () => { await loadKeeperRosterSource('turns', 'manual') })
    await waitFor(() => expect(elapsed()).toBe(wall - started))
    turns = []
    await act(async () => { await loadKeeperRosterSource('turns', 'manual') })
    await waitFor(() => expect(row()?.activity).toBe('unobserved'))
    expect(elapsed()).toBeNull()
    turns = [{ keeper_name: 'ada', status: 'ok', turn: null }]
    await act(async () => { await loadKeeperRosterSource('turns', 'manual') })
    await waitFor(() => expect(row()?.activity).toBe('idle'))
    expect(elapsed()).toBeNull()
    expect(drawn.at(-1)).toBe(stage)
  })

  it('shows the list with one line when the look cannot be drawn, and tries again when it is chosen again', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    made.load = async () => ({ css: '', fonts: [], mount: () => { throw new NoGpu('webgl2') } })
    updateUserPrefs({ lanesLook: 'glass' })
    await mount()
    expect(await screen.findByTestId('lanes-look-failed')).toBeTruthy()
    expect(screen.queryByTestId('lanes-look')).toBeNull()
    expect(userPrefs.value.lanesLook).toBe('glass')

    made.load = draws
    await act(async () => { fireEvent.click(screen.getByTestId('lanes-looks')) })
    await chooseIt()
    await waitFor(() => expect(drawn).toHaveLength(1))
    expect(screen.queryByTestId('lanes-look-failed')).toBeNull()
  })

  it('gives a low window the list, and draws the look when the window is high again', async () => {
    viewportHeight.value = 480
    updateUserPrefs({ lanesLook: 'glass' })
    await mount()
    expect(await screen.findByTestId('lanes-look-failed')).toBeTruthy()
    expect(screen.queryByTestId('lanes-look')).toBeNull()

    await act(async () => { viewportHeight.value = 900 })
    expect(await screen.findByTestId('lanes-look')).toBeTruthy()
    expect(screen.queryByTestId('lanes-look-failed')).toBeNull()
  })

  it('gives a narrow window the list, and draws the look when the window is wide again', async () => {
    let width = 700
    vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockImplementation(() => width)
    const told = new Set<() => void>()
    vi.stubGlobal('ResizeObserver', class {
      private readonly tell: () => void
      constructor(tell: () => void) { this.tell = tell }
      observe() { told.add(this.tell) }
      unobserve() {}
      disconnect() { told.delete(this.tell) }
    })
    updateUserPrefs({ lanesLook: 'glass' })
    await mount()
    expect(await screen.findByTestId('lanes-look-failed')).toBeTruthy()
    expect(screen.queryByTestId('lanes-look')).toBeNull()

    width = 1500
    await act(async () => { for (const tell of told) tell() })
    expect(await screen.findByTestId('lanes-look')).toBeTruthy()
    expect(screen.queryByTestId('lanes-look-failed')).toBeNull()
  })

  it('gives a phone the list, whatever was chosen elsewhere', async () => {
    const observe = vi.spyOn(ResizeObserver.prototype, 'observe')
    screenShortSide.value = 390
    viewportWidth.value = 390
    updateUserPrefs({ lanesLook: 'glass' })
    await mount()
    const pane = await screen.findByTestId('lanes-workflows-root')
    expect(observe.mock.calls.some(([node]) => node === pane)).toBe(false)
    expect(screen.queryByTestId('lanes-look')).toBeNull()
    expect(screen.queryByTestId('lanes-look-glass')).toBeNull()
    await act(async () => { fireEvent.click(screen.getByTestId('lanes-view-flows')) })
    expect(userPrefs.value.lanesLook).toBe('glass')
    await act(async () => {
      screenShortSide.value = 1080
      viewportWidth.value = 1440
    })
    expect(await screen.findByTestId('lanes-look')).toBeTruthy()
    expect(observe.mock.calls.some(([node]) => node === pane)).toBe(true)
  })
})
