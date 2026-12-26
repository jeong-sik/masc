// @vitest-environment happy-dom
/** Choosing a look on the Lanes screen, and what it shows when that look cannot be drawn. */

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../../core/auth'
import { resetRelayEnvironmentForTest } from '../../../core/relay-environment'
import { resourceCache } from '../../../core/resource-cache'
import { resetUserPrefs, updateUserPrefs, userPrefs } from '../../../lib/user-prefs'
import { navigate, resetRouterForTests } from '../../../routes/router'
import { resetShellStateForTests, screenShortSide, viewportHeight, viewportWidth } from '../../../shell/shell-state'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { graphqlOperation } from '../../../test-support/graphql-request'
import {
  isKeepersRosterGqlUrl, isKeepersTurnsGqlUrl, makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope,
} from '../../../test-support/keepers-graphql'
import { routed } from '../../../test-support/routed-screen'
import { WorkflowsTab } from '../workflows-tab'
import { resetWorkflowsTabReadsForTest } from '../workflows-tab-reads'
import { NoGpu, type LookModule, type LookStage } from '../../../flow-views/look'
import './look-card-ask'

const made = vi.hoisted(() => ({ load: null as null | (() => Promise<unknown>) }))
vi.mock('../../../flow-views/catalogue', async () => {
  const { LANES_LOOK_PREFS } = await import('../../../lib/user-prefs')
  const look = { name: '시험', ground: 'black', ink: 'white', accent: 'gold', small: '', load: () => made.load?.() }
  return { LOOKS: Object.fromEntries(LANES_LOOK_PREFS.filter((id) => id !== 'list').map((id) => [id, look])) }
})

const drawn: LookStage[] = []
const draws = async (): Promise<LookModule> => ({
  css: '', fonts: [], mount: (stage) => { drawn.push(stage); return { draw: () => false, box: () => null } },
})
const json = (body: unknown) => new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })

let rosterStatus = 200
const picker = () => screen.findByTestId('lanes-look-glass')

describe('a look on the Lanes screen', () => {
  beforeEach(() => {
    drawn.length = 0
    rosterStatus = 200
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
        if (rosterStatus !== 200) return new Response('down', { status: rosterStatus })
        return json(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'ada' }] }))
      }
      if (isKeepersTurnsGqlUrl(url, init)) return json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      if (graphqlOperation(url, init) === 'WorkflowsTabQuery') return json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
      return new Response('down', { status: 502 })
    })
  })
  afterEach(() => {
    cleanup()
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    resetUserPrefs()
    resetShellStateForTests()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  const mount = () => act(async () => {
    render(routed(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => navigate(path), onInspect: vi.fn() }))
  })
  const chooseIt = async () => { const button = await picker(); await act(async () => { fireEvent.click(button) }) }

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

  it('says it when the Keepers could not be read, and draws no look that would count none', async () => {
    rosterStatus = 500
    updateUserPrefs({ lanesLook: 'glass' })
    await mount()
    expect(await screen.findByTestId('lanes-look-line')).toBeTruthy()
    expect(drawn).toHaveLength(0)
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
    screenShortSide.value = 390
    viewportWidth.value = 390
    updateUserPrefs({ lanesLook: 'glass' })
    await mount()
    expect(screen.queryByTestId('lanes-look')).toBeNull()
    expect(screen.queryByTestId('lanes-look-glass')).toBeNull()
    await act(async () => { fireEvent.click(screen.getByTestId('lanes-view-flows')) })
    expect(userPrefs.value.lanesLook).toBe('glass')
  })
})
