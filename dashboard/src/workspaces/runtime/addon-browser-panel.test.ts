// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { REFRESH_MIN_BUSY_MS } from '../../components/primitives/refresh-button'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { entityPath, ROUTE } from '../../routes/paths'
import { navigate, resetRouterForTests } from '../../routes/router'
import { TopBar } from '../../shell/top-bar'
import {
  isLaneAddonsRelayUrl,
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
  laneAddonsRelayData,
  laneAddonsRelayUnavailable,
} from '../../test-support/lane-addons-graphql'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { readLaneAddons } from './addon-address'
import { AddonsTab } from './addons-tab'
import { blue, green, browserRack, browserWorker } from './addon-browser.test-fixture'
import type { BrowserClientRow, LaneAddonsPayload } from './types'

const clientsPath = '/api/v1/dashboard/browser-lane/clients'
const readPath = '/api/v1/dashboard/browser-lane/read'
const rackPath = '/api/v1/lane-addons'
const tab = { id: 41, title: 'Work in progress', url: 'https://example.test/doc', active: true }
const inventory = (clients: readonly BrowserClientRow[] = [green, blue]) =>
  Response.json({ ok: true, data: { clients, inventoryComplete: true, inventoryIssues: [] } })
const tabData = (client = blue) => ({ clientId: client.clientId, browserSpace: client.space, tabs: [tab] })
const tabs = () => Response.json({ ok: true, data: tabData() })

function deferred() {
  let release!: (response: Response) => void
  const pending = new Promise<Response>((resolve) => { release = resolve })
  return { pending, release }
}

describe('Add-ons browser connections', () => {
  let rack: LaneAddonsPayload
  let rackUnavailable: boolean
  let events: Set<observer.ObserverListener>
  let reconnects: Set<observer.ReconnectListener>
  let requests: string[]
  let reads: unknown[]
  let getClients: () => Promise<Response> | Response
  let readTabs: () => Promise<Response> | Response
  const inspect = vi.fn()

  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'worker' })
    inspect.mockClear()
    events = new Set()
    reconnects = new Set()
    requests = []
    reads = []
    rack = browserRack()
    rackUnavailable = false
    getClients = () => inventory()
    readTabs = tabs
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((f) => {
      events.add(f)
      return () => events.delete(f)
    })
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((f) => {
      reconnects.add(f)
      return () => reconnects.delete(f)
    })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input)
      requests.push(path)
      if (isLaneAddonsRelayUrl(path)) return rackUnavailable ? Response.json(laneAddonsRelayUnavailable('rack unavailable')) : Response.json(laneAddonsRelayData(rack))
      if (path === clientsPath) return getClients()
      if (path === readPath) {
        reads.push(JSON.parse(String(init?.body)))
        return readTabs()
      }
      if (path === rackPath + '/asks') return Response.json({ asks: [] })
      if (path === rackPath + '/subscriptions') return Response.json({ source_revision: null, reader_states: [], subscriptions: [] })
      if (laneAddonDeclarationSourcePath(input, init) !== null) return Response.json(laneAddonDeclarationRelayData({
        file_name: 'browser.toml', source_path: '/config/browser.toml', source_text: 'id = "browser"\n', source_revision: 'source',
        installation_id: 'browser', enabled: true, run_id: 'browsers', binding: { sources: [] }, validation: { messages: [] },
      }))
      return Response.json({})
    }))
  })

  afterEach(() => {
    cleanup()
    resetRouterForTests()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    vi.useRealTimers()
    resourceCache.clearAll()
    resetAuthStateForTests()
  })

  const open = (entityId?: string) => render(html`
    <${RoutedScreen} screen=${AddonsTab} subroute="addons" entityId=${entityId} onInspect=${inspect} onNavigate=${navigate} />
  `)
  const count = (path: string) =>
    path === rackPath
      ? requests.filter(isLaneAddonsRelayUrl).length
      : requests.filter((value) => value === path).length
  const panel = () => within(screen.getByTestId('browser-lane-section'))
  const button = () => panel().getByRole('button', { name: 'Open Tabs 읽기' })
  const send = async (data: object) => {
    const frame = { event: 'message', data, raw: '{}', id: null }
    await act(async () => {
      resourceCache.invalidateTopics(observer.extractObserverTopics(frame))
      for (const listener of events) listener(frame)
      await vi.runOnlyPendingTimersAsync()
    })
  }

  it('selects by committed connection id across reversed inventories and holds the same controls through SSE and refresh', async () => {
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    expect(panel().getByText('Blue')).toBeTruthy()
    expect(panel().queryByText('Green')).toBeNull()
    const initial = button()
    const slowTabs = deferred()
    readTabs = () => slowTabs.pending
    fireEvent.click(initial)
    expect(reads).toEqual([{ lane: 'live', clientId: blue.clientId }])
    vi.useFakeTimers()
    rack = browserRack(2)
    await send({ type: 'workspace_dataset_changed', dataset: 'lane_addons', instance_id: 'first' })
    await send({ type: 'dataset_invalidation', dataset: 'goals' })
    expect(count(rackPath)).toBe(2)
    expect(count(clientsPath)).toBe(1)
    expect(initial.isConnected).toBe(true)
    await act(async () => slowTabs.release(tabs()))
    expect(button()).toBe(initial)
    expect(inspect).not.toHaveBeenCalled()
    const result = panel().getByText(tab.title)
    const slowInventory = deferred()
    getClients = () => slowInventory.pending
    await act(async () => { fireEvent.click(panel().getByRole('button', { name: '연결 새로고침' })) })
    expect(count(clientsPath)).toBe(2)
    expect(result.isConnected).toBe(true)
    await act(async () => slowInventory.release(inventory([blue, green])))
    expect(button()).toBe(initial)
    expect(result.isConnected).toBe(true)
    expect(reads).toHaveLength(1)
    fireEvent.click(panel().getByRole('button', { name: '탭 상세 보기' }))
    expect(inspect.mock.calls[0]?.[0].data).toEqual([tab])
  })

  it.each(['host', 'worker'])('drops only tabs from a connection the %s confirmed was lost', async (source) => {
    open()
    fireEvent.click(await screen.findByRole('button', { name: 'Open Tabs 읽기' }))
    await screen.findByText(tab.title)
    const refuse = async (clientId: string) => {
      const selection = { error: 'selected_client_disconnected', clientId }
      const data = source === 'host' ? selection : {
        reply: 'issue', browserSelection: { lane: 'live', clientId: blue.clientId },
        answer: { status: 'selection_error', error: selection },
      }
      readTabs = () => Response.json({ ok: false, error: 'connection unavailable', data }, { status: 503 })
      await act(async () => { fireEvent.click(button()) })
    }
    readTabs = () => Response.json({
      ok: false, error: 'connection unavailable', data: { clientId: blue.clientId, inventoryComplete: false },
    }, { status: 503 })
    await act(async () => { fireEvent.click(button()) })
    expect(panel().getByText(tab.title)).toBeTruthy()
    await refuse(green.clientId)
    expect(panel().getByText(tab.title)).toBeTruthy()
    expect(panel().getByRole('button', { name: '탭 상세 보기' })).toBeTruthy()
    await refuse(blue.clientId)
    expect(panel().queryByText(tab.title)).toBeNull()
    expect(panel().queryByRole('button', { name: '탭 상세 보기' })).toBeNull()
    expect(panel().getByRole('button', { name: '연결 새로고침' }).hasAttribute('disabled')).toBe(false)
    expect(reads).toEqual(Array(4).fill({ lane: 'live', clientId: blue.clientId }))
    expect(count(clientsPath)).toBe(1)
  })

  it('keeps refresh busy until the one replacement inventory answers, without asking for another refresh', async () => {
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    const replacement = { ...blue, clientId: 'reconnected' }
    rack = browserRack(2, replacement)
    const replacementInventory = deferred()
    getClients = () => replacementInventory.pending
    const refresh = panel().getByRole('button', { name: '연결 새로고침' })
    vi.useFakeTimers()
    await act(async () => { fireEvent.click(refresh) })
    await act(async () => { await vi.advanceTimersByTimeAsync(REFRESH_MIN_BUSY_MS) })
    expect(count(clientsPath)).toBe(2)
    expect(refresh.getAttribute('aria-busy')).toBe('true')
    expect(panel().queryByText(/공유 연결을 확인하지 못했습니다/)).toBeNull()
    expect(panel().queryByRole('button', { name: 'Open Tabs 읽기' })).toBeNull()
    await act(async () => replacementInventory.release(inventory([replacement, green])))
    expect(refresh.getAttribute('aria-busy')).toBe('false')
    vi.useRealTimers()
    readTabs = () => Response.json({ ok: true, data: tabData(replacement) })
    fireEvent.click(button())
    await screen.findByText(tab.title)
    expect(reads).toEqual([{ lane: 'live', clientId: replacement.clientId }])
  })

  it('defers another running worker’s observation until selection, and does not poll hidden browser or music controls', async () => {
    const other = browserWorker('other', {
      addon_id: 'other', title: 'Other', run_id: 'other', package: { ui_category: 'analysis' },
    })
    authSession.value = makeSignedInSession({ role: 'admin' })
    rack = { ...rack, instances: [...rack.instances, other] }
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    vi.useFakeTimers()
    await send({ type: 'workspace_dataset_changed', dataset: 'lane_addons', instance_id: other.instance_id })
    expect(count(rackPath)).toBe(1)
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: /Other/ })) })
    expect(count(rackPath)).toBe(2)
    expect(screen.queryByTestId('browser-lane-section')).toBeNull()
    await send({ type: 'workspace_dataset_changed', dataset: 'lane_addons', instance_id: 'first' })
    await act(async () => { for (const listener of reconnects) listener() })
    expect(count(clientsPath)).toBe(1)
    expect(count('/api/v1/music/capabilities')).toBe(0)
  })

  it('keeps tab results local to the worker and discards delayed replies after a selection or session change', async () => {
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    const old = deferred()
    readTabs = () => old.pending
    fireEvent.click(button())
    fireEvent.click(screen.getByRole('button', { name: /Green/ }))
    expect(panel().getByText('Green')).toBeTruthy()
    expect(panel().queryByText('Blue')).toBeNull()
    await act(async () => old.release(tabs()))
    expect(screen.queryByText(tab.title)).toBeNull()
    expect(inspect).not.toHaveBeenCalled()
    const next = deferred()
    readTabs = () => next.pending
    fireEvent.click(button())
    expect(reads.at(-1)).toEqual({ lane: 'live', clientId: green.clientId })
    await act(async () => { bumpSessionEpoch() })
    await act(async () => next.release(tabs()))
    expect(screen.queryByText(tab.title)).toBeNull()
    expect(inspect).not.toHaveBeenCalled()
  })

  it('never routes by a matching space name or a row from an old observation', async () => {
    const replacement = { ...blue, clientId: 'reopened' }
    getClients = () => inventory([replacement, green])
    open()
    await screen.findByText(/공유 연결을 확인하지 못했습니다/)
    expect(panel().queryByRole('button', { name: 'Open Tabs 읽기' })).toBeNull()
    rack = { ...browserRack(3, replacement), rows: browserRack(2, replacement).rows }
    await act(async () => { await readLaneAddons('manual') })
    expect(panel().queryByRole('button', { name: 'Open Tabs 읽기' })).toBeNull()
    readTabs = () => Response.json({ ok: true, data: tabData(replacement) })
    rack = browserRack(3, replacement)
    await act(async () => { await readLaneAddons('manual') })
    fireEvent.click(button())
    await screen.findByText(tab.title)
    expect(reads).toEqual([{ lane: 'live', clientId: replacement.clientId }])
  })

  it('keeps the previous read marked stale on a temporary failure, removes it on confirmed disconnect and does not replay tab reads', async () => {
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    fireEvent.click(button())
    await screen.findByText(tab.title)
    getClients = () => Response.json({ error: 'snapshot failed' }, { status: 502 })
    await act(async () => { for (const listener of reconnects) listener() })
    expect(panel().getByRole('alert').textContent).toContain('snapshot failed')
    expect(button().hasAttribute('disabled')).toBe(true)
    expect(panel().getByText(tab.title)).toBeTruthy()
    getClients = () => inventory([green])
    await act(async () => { for (const listener of reconnects) listener() })
    expect(panel().queryByText(tab.title)).toBeNull()
    expect(reads).toHaveLength(1)
  })

  it('reports incomplete tab reads and distinguishes malformed data from a successful empty read', async () => {
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    readTabs = () => Response.json({ ok: true, data: { ...tabData(), complete: false, tabs: [], unavailableTabs: [{ id: 4, error: 'busy' }] } })
    fireEvent.click(button())
    await screen.findByText(/일부 탭/)
    expect(screen.queryByText(/열린 탭 0개/)).toBeNull()
    readTabs = () => Response.json({ ok: true, data: { ...tabData(), tabs: undefined } })
    fireEvent.click(button())
    expect((await panel().findByRole('alert')).textContent).toContain('tabs')
    readTabs = () => Response.json({ ok: true, data: { ...tabData(), tabs: [] } })
    fireEvent.click(button())
    await screen.findByText(/열린 탭 0개/)
    expect(panel().queryByRole('alert')).toBeNull()
  })

  it('keeps readable partial results and rejects inconsistent inventories on refresh', async () => {
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    const unread = [{ id: 4, error: 'busy' }]
    readTabs = () => Response.json({ ok: true, data: { ...tabData(), complete: false, unavailableTabs: unread } })
    fireEvent.click(button())
    const prior = await panel().findByText(tab.title)
    expect(panel().getByText(/확인한 탭 1개/)).toBeTruthy()
    for (const invalid of [
      { tabs: [], unavailableTabs: unread },
      { tabs: [], complete: true, unavailableTabs: unread },
      { complete: false, unavailableTabs: [{ id: tab.id, error: 'busy' }] },
      { complete: false, unavailableTabs: [{ id: 1 }] },
      { complete: false },
      { tabs: [tab, tab] },
      { tabs: [{ ...tab, id: -1 }] },
    ]) {
      readTabs = () => Response.json({ ok: true, data: { ...tabData(), ...invalid } })
      fireEvent.click(button())
      await panel().findByRole('alert')
      expect(prior.isConnected).toBe(true)
      expect(panel().queryByText(/열린 탭 \d+개/)).toBeNull()
    }
    readTabs = tabs
    fireEvent.click(button())
    await panel().findByText(/열린 탭 1개/)
    expect(panel().queryByRole('alert')).toBeNull()
    expect(panel().queryByText(/일부 탭/)).toBeNull()
  })

  it('keeps the selected tab snapshot through a rack outage and a failed worker snapshot without authorizing new commands', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    fireEvent.click(button())
    const result = await screen.findByText(tab.title)
    fireEvent.click(screen.getByRole('button', { name: '등록 해제' }))
    await screen.findByRole('alertdialog')
    rackUnavailable = true
    await act(async () => { await readLaneAddons('manual') })
    expect(screen.getByText(/rack unavailable/)).toBeTruthy()
    expect(screen.queryByRole('alertdialog')).toBeNull()
    expect(button().hasAttribute('disabled')).toBe(true)
    expect(result.isConnected).toBe(true)
    rackUnavailable = false
    getClients = () => Response.json({ ok: true, data: {
      inventoryComplete: false, clients: [green],
      inventoryIssues: [{ kind: 'unavailable', instanceId: 'first', message: 'worker unavailable' }],
    } })
    await act(async () => { for (const listener of reconnects) listener() })
    expect(panel().getByText('worker unavailable')).toBeTruthy()
    expect(button().hasAttribute('disabled')).toBe(true)
    expect(result.isConnected).toBe(true)
    getClients = () => inventory()
    await act(async () => { for (const listener of reconnects) listener() })
    expect(button().hasAttribute('disabled')).toBe(false)
    expect(result.isConnected).toBe(true)
    expect(reads).toHaveLength(1)
  })

  it('lets the operator retry a missing worker snapshot without reading any tab until requested', async () => {
    const reason = 'worker snapshot could not be read'
    getClients = () => Response.json({ ok: true, data: {
      inventoryComplete: false, clients: [green],
      inventoryIssues: [{ kind: 'unavailable', instanceId: 'first', message: reason }],
    } })
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    const warning = panel().getByRole('alert')
    const refresh = panel().getByRole('button', { name: '연결 새로고침' })
    expect(warning.textContent).toContain(refresh.textContent)
    const details = panel().getByText(reason).closest('details')
    expect(details?.open).toBe(false)
    expect(warning.contains(details)).toBe(false)
    expect(button().hasAttribute('disabled')).toBe(true)
    getClients = () => inventory()
    await act(async () => { fireEvent.click(refresh) })
    expect(panel().queryByRole('alert')).toBeNull()
    expect(button().hasAttribute('disabled')).toBe(false)
    expect(count(clientsPath)).toBe(2)
    expect(reads).toEqual([])
    fireEvent.click(button())
    await screen.findByText(tab.title)
    expect(reads).toEqual([{ lane: 'live', clientId: blue.clientId }])
  })

  it('follows the same menu link again after a rack pick, without reading any tabs', async () => {
    rack = { ...rack, instances: rack.instances.map(item => ({ ...item, stopping: false })) }
    resetRouterForTests(entityPath(ROUTE.lanesAddons, 'browser'))
    render(html`<${TopBar} />`)
    open('browser')
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    const links = screen.getByTestId('addon-instance-menu')
    fireEvent.click(links.querySelector('summary')!)
    const link = within(links).getByRole('link', { name: /Browser/ })
    expect(link.querySelector('.is-live')).not.toBeNull()
    fireEvent.click(screen.getByRole('button', { name: /Green/ }))
    rack = browserRack(2)
    await act(async () => { await readLaneAddons('manual') })
    expect(panel().getByText('Green')).toBeTruthy()
    const list = screen.getByRole('button', { name: '목록' })
    fireEvent.click(list)
    expect(list.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(link)
    expect(await panel().findByText('Blue')).toBeTruthy()
    expect(list.getAttribute('aria-pressed')).toBe('false')
    expect(reads).toEqual([])
  })

  it('reopens a linked detail from the list and keeps the result already read', async () => {
    resetRouterForTests(entityPath(ROUTE.lanesAddons, 'browser'))
    open('browser')
    fireEvent.click(await screen.findByRole('button', { name: 'Open Tabs 읽기' }))
    const result = await screen.findByText(tab.title)
    const list = screen.getByRole('button', { name: '목록' })
    fireEvent.click(list)
    expect(list.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(within(screen.getByTestId('addon-address-opened')).getByRole('button', { name: 'browser 다시 열기' }))
    expect(list.getAttribute('aria-pressed')).toBe('false')
    expect(panel().getByText(tab.title)).toBe(result)
    expect(reads).toEqual([{ lane: 'live', clientId: blue.clientId }])
  })

  it('reopens the linked past record when its worker and installation have different ids', async () => {
    const config = rack.configuration!
    const retained = (worker: string, owner: string, revision: string) => browserWorker(worker, {
      addon_id: 'browser', configuration: { id: owner, revision },
      runtime_presence: 'retained', phase: { kind: 'detached' },
    })
    rack = {
      ...rack, rows: [],
      configuration: { ...config, declarations: [{
        ...config.declarations[0]!, instance_id: null, application: { kind: 'inactive' },
      }] },
      instances: [
        retained('other', 'elsewhere', 'rev'),
        retained('target', 'browser', 'rev'),
        retained('outdated', 'browser', 'prior'),
      ],
    }
    resetRouterForTests(entityPath(ROUTE.lanesAddons, 'browser'))
    render(html`<${TopBar} />`)
    open('browser')
    const menu = await screen.findByTestId('addon-instance-menu')
    fireEvent.click(menu.querySelector('summary')!)
    const link = within(menu).getByRole('link', { name: /Browser/ })
    const record = (id: string) => document.querySelector<HTMLButtonElement>(`button[data-instance-id="${id}"]`)!
    await vi.waitFor(() => expect(record('target')?.getAttribute('aria-pressed')).toBe('true'))
    fireEvent.click(record('other'))
    expect(record('other').getAttribute('aria-pressed')).toBe('true')
    const list = screen.getByRole('button', { name: '목록' })
    fireEvent.click(list)
    expect(list.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(link)
    expect(record('target').getAttribute('aria-pressed')).toBe('true')
    expect(list.getAttribute('aria-pressed')).toBe('false')
    expect(count(clientsPath)).toBe(0)
  })

  const retireAddressedWorker = async () => {
    rack = {
      ...rack,
      instances: [browserWorker('first', { runtime_presence: 'retained', phase: { kind: 'detached' } }), rack.instances[1]!],
      rows: rack.rows.filter((row) => row.lane_id === 'second/browser/connections'),
    }
    getClients = () => inventory([green])
    await act(async () => { await readLaneAddons('manual') })
  }

  it('keeps the chosen browser and its tabs when the address moves to history', async () => {
    open('browser')
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    fireEvent.click(screen.getByRole('button', { name: /Green/ }))
    readTabs = () => Response.json({ ok: true, data: tabData(green) })
    fireEvent.click(button())
    const result = await screen.findByText(tab.title)
    await retireAddressedWorker()
    expect(result.isConnected).toBe(true)
    expect(panel().getByText('Green')).toBeTruthy()
    expect(reads).toEqual([{ lane: 'live', clientId: green.clientId }])
  })

  it('still follows the addressed browser to history after selecting its own row', async () => {
    open('browser')
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    fireEvent.click(screen.getByRole('button', { name: /Blue/ }))
    await retireAddressedWorker()
    expect(screen.getByRole('button', { name: /과거 분리·실패 이력/ }).getAttribute('aria-pressed')).toBe('true')
    expect(screen.queryByTestId('browser-lane-section')).toBeNull()
  })

  it('retains the default worker being read as another group moves ahead of it', async () => {
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    fireEvent.click(button())
    const result = await screen.findByText(tab.title)
    const peer = (id: string) => browserWorker(id, { addon_id: id, run_id: 'another', package: {} })
    rack = { ...rack, instances: [rack.instances[0]!, peer('one'), peer('two')] }
    getClients = () => inventory([blue])
    await act(async () => { await readLaneAddons('manual') })
    expect(result.isConnected).toBe(true)
    expect(screen.getByRole('button', { name: /Blue/ }).getAttribute('aria-pressed')).toBe('true')
    expect(reads).toHaveLength(1)
  })

  it('rejects a tab response carrying a different connection or Space', async () => {
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    for (const other of [{ ...blue, clientId: green.clientId }, { ...blue, space: green.space }]) {
      readTabs = () => Response.json({ ok: true, data: tabData(other) })
      fireEvent.click(button())
      await panel().findByRole('alert')
      expect(panel().queryByText(tab.title)).toBeNull()
    }
  })

  it('updates actor activity without replacing tabs, then drops the old result when a Space is replaced', async () => {
    open()
    await screen.findByRole('button', { name: 'Open Tabs 읽기' })
    fireEvent.click(button())
    const result = await screen.findByText(tab.title)
    const work = { actor: 'keeper/editor', requestId: 'req', action: 'page.read', tabId: 41, phase: 'running' }
    const updated = { ...blue, lastActivities: [{ work, outcome: 'returned' }] }
    rack = browserRack(2, updated)
    await act(async () => { await readLaneAddons('manual') })
    expect(panel().getByText(work.actor)).toBeTruthy()
    expect(panel().getByText(work.action)).toBeTruthy()
    expect(result.isConnected).toBe(true)
    expect(count(clientsPath)).toBe(1)
    const next = { ...blue, space: { id: 90, name: 'Blue' } }
    rack = browserRack(3, next)
    getClients = () => inventory([next])
    await act(async () => { await readLaneAddons('manual') })
    expect(count(clientsPath)).toBe(2)
    expect(screen.queryByText(tab.title)).toBeNull()
    expect(button().hasAttribute('disabled')).toBe(false)
    expect(reads).toHaveLength(1)
  })

  it.each([
    browserWorker('hidden', { visibility: { kind: 'operator' } }),
    browserWorker('hidden', { phase: { kind: 'failed' } }),
    browserWorker('hidden', { runtime_presence: 'retained', phase: { kind: 'detached' } }),
    browserWorker('hidden', { package: { ui_category: 'browser' } }),
  ])('does not probe shared connections for an ineligible worker %j', async (hidden) => {
    rack = { configuration: null, instances: [hidden], rows: [], coverage: [] }
    open('browser-ego')
    await vi.waitFor(() => expect(document.querySelector('[data-instance-id="hidden"]')).toBeTruthy())
    expect(count(clientsPath)).toBe(0)
  })
})
