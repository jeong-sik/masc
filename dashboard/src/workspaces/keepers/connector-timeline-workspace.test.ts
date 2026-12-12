import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { flushSync } from 'react-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { observedValue, resourceCache } from '../../core/resource-cache'
import { releaseAllViewStreams } from '../../core/view-stream-slot'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeepersWorkspace } from './index'
import { loadKeeperRosterSource, readKeeperRosterSources } from './keepers-api'
import { readKeeperIdentityConnections, type IdentityConnection } from './keeper-identity-connections'

vi.mock(import('./keeper-identity-connections'), async original => ({
  ...(await original()),
  readKeeperIdentityConnections: vi.fn(),
  useKeeperIdentityConnections: vi.fn(),
  loadKeeperIdentityConnections: vi.fn(),
}))

const github: IdentityConnection = { providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }
const notion: IdentityConnection = { providerId: 'notion', providerLabel: 'Notion', state: { kind: 'off' } }
const operator = { kind: 'operator' }
const keepers = [
  { name: 'studio', ownership: operator },
  { name: 'art', ownership: operator },
  { name: 'offline', ownership: operator },
  { name: 'unattached', ownership: operator },
  { name: 'private', ownership: { kind: 'person', owner_account_id: 'other' } },
  { name: 'unknown' },
]
function route() {
  const r = currentRoute.value
  return html`<${KeepersWorkspace} subroute=${r.subroute} entityId=${r.entityId}
    entityTab=${r.entityTab} onNavigate=${resetRouterForTests} onInspect=${vi.fn()} />`
}

function network(options: { truncated?: boolean; full?: boolean; roster?: typeof keepers; hold?: Promise<void> } = {}) {
  const calls: string[] = []
  const limits: number[] = []
  const originals: string[] = []
  const instance = { id: 'one' }
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
    const { pathname } = url
    if (pathname === '/api/v1/gate/keepers') {
      const name = url.searchParams.get('name')
      const roster = options.roster ?? keepers
      return Response.json({
        keepers: name ? roster.filter(row => row.name === name) : roster, observer_instance_id: instance.id,
        total: name ? 1 : roster.length + Number(!!options.truncated), truncated: !name && options.truncated === true,
      })
    }
    if (pathname === '/api/v1/keepers/turns') return Response.json({ rows: [], observer_instance_id: instance.id })
    const keeper = pathname.split('/').at(-2)
    if (pathname.endsWith('/tool-calls')) {
      calls.push(keeper ?? '')
      limits.push(Number(url.searchParams.get('limit')))
      if (options.hold) await options.hold
      if (keeper === 'offline') return Response.json({ error: 'unavailable' }, { status: 503 })
      return Response.json({
        keeper, health: 'ok', entries: [
          { record_kind: 'tool_call', keeper, tool: 'github_get_pr_info', ts: keeper === 'studio' ? 300 : 100,
            execution_id: 'shared', wire_outcome: 'ok', duration_ms: 15, output: 'clipped preview' },
          { record_kind: 'tool_call', keeper, tool: 'notion_misc', ts: 200, wire_outcome: 'error', output: 'lookup error' },
          { record_kind: 'tool_call', keeper, tool: 'notgithub_fake', ts: 201, wire_outcome: 'ok', output: 'unrelated' },
          ...(options.full ? Array.from({ length: 47 }, () => ({ keeper, record_kind: 'lifecycle_event' })) : []),
        ],
      })
    }
    if (pathname.endsWith('/tool-result')) {
      originals.push(keeper ?? '')
      const content = JSON.stringify({ number: 1, title: keeper + ' revision' + (instance.id === 'one' ? '' : ' v2'), state: 'open' })
      return Response.json({
        state: 'page', keeper, execution_id: 'shared', recorded_bytes: content.length,
        page: { ok: true, encoding: 'utf-8', content, offset: 0, next_offset: content.length, total_bytes: content.length, eof: true },
      })
    }
    return Response.json({ keepers: [], rows: [], messages: [], has_more: false })
  }))
  return { calls, originals, instance, limits }
}

describe('Keeper workspace connector timeline', () => {
  beforeEach(() => {
    window.localStorage.clear()
    resetAuthStateForTests()
    resetObserverStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.stubGlobal('IntersectionObserver', undefined)
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper: new Map([
      ['studio', [github]], ['art', [github, notion]], ['offline', [github]],
      ['private', [github]], ['unknown', [github]],
    ]) }))
    resetRouterForTests('/keepers')
  })
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    releaseAllViewStreams()
    resourceCache.clearAll()
    resetObserverStateForTests()
    resetAuthStateForTests()
    resetRouterForTests()
  })

  it('opens on demand, joins only visible connected Keepers and filters without another history read', async () => {
    const { calls, originals } = network()
    const view = render(html`<${route} />`)
    const open = await view.findByRole('button', { name: '커넥터 타임라인' })
    expect(calls).toEqual([])
    fireEvent.click(open)
    await view.findByText('#1 · studio revision', {}, { timeout: 4500 })
    expect(view.getByText('#1 · art revision')).toBeTruthy()
    expect(calls.sort()).toEqual(['art', 'offline', 'studio'])
    expect(originals.sort()).toEqual(['art', 'studio'])
    expect(view.getByText('현재 꺼짐')).toBeTruthy()
    expect(view.getByText(/조회 실패 또는 일부 기록/)).toBeTruthy()
    const labels = () => view.getAllByRole('article').map(r => r.getAttribute('aria-label'))
    expect(labels()).toEqual(['studio · GitHub · PR 조회', 'art · Notion · misc', 'art · GitHub · PR 조회'])
    fireEvent.click(view.getByRole('button', { name: 'studio Keeper만 보기' }))
    await waitFor(() => expect(labels()).toEqual(['studio · GitHub · PR 조회']))
    fireEvent.click(view.getByRole('button', { name: '필터 초기화' }))
    await view.findByText('#1 · art revision')
    fireEvent.click(view.getByRole('button', { name: '최신순' }))
    await waitFor(() => expect(labels()[0]).toBe('art · GitHub · PR 조회'))
    expect(originals).toHaveLength(2)
    expect(calls).toHaveLength(3)
    expect(view.queryByText('clipped preview')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Keeper' }))
    fireEvent.click(view.getByRole('button', { name: 'offline' }))
    expect(await view.findByText(/조회가 불완전합니다/)).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '필터 초기화' }))
    await view.findByText('#1 · art revision')
    fireEvent.click(view.getByRole('button', { name: '최신순' }))
    await waitFor(() => expect(labels()[0]).toBe('art · GitHub · PR 조회'))
    fireEvent.click(view.getAllByRole('button', { name: '대화 열기' })[0]!)
    expect(currentRoute.peek().path).toBe('/keepers/art/chat')
  })

  it('prioritizes the selection before the deferred rows render, even before the first history arrives', async () => {
    const roster = ['art', 'audio', 'design', 'print', 'studio', 'voice'].map(name => ({ name, ownership: operator }))
    const byKeeper = new Map(roster.map(({ name }) => [name, [github]]))
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper }))
    let release!: () => void
    const hold = new Promise<void>(resolve => { release = resolve })
    const { calls } = network({ roster, hold })
    resetRouterForTests('/keepers?view=connectors')
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: 'Keeper' }))
    const choice = view.getByRole('button', { name: 'voice' })
    const started = calls.length
    expect(started).toBeGreaterThan(0)
    expect(calls).not.toContain('voice')
    await act(async () => {
      flushSync(() => choice.click())
      expect(choice.getAttribute('aria-pressed')).toBe('true')
      release()
      await vi.waitFor(() => expect(calls.length).toBeGreaterThan(started))
    })
    expect(calls[started]).toBe('voice')
    await view.findByText('#1 · voice revision')
    expect(calls.slice().sort()).toEqual(roster.map(r => r.name))
  })

  it('retains a Keeper filter and the deeper history across a connection switch, but evicts detached results', async () => {
    const { limits, originals } = network({ full: true })
    resetRouterForTests('/keepers?view=connectors')
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    const pane = view.getByRole('region', { name: '워크스페이스 커넥터' })
    pane.scrollTop = 900
    fireEvent.click(view.getByRole('button', { name: 'Keeper' }))
    fireEvent.click(view.getByRole('button', { name: 'studio' }))
    await waitFor(() => expect(view.queryByText('#1 · art revision')).toBeNull())
    expect(pane.scrollTop).toBe(900)
    fireEvent.click(view.getByRole('button', { name: '완료' }))
    expect(pane.scrollTop).toBe(0)
    fireEvent.click(await view.findByRole('button', { name: '이전 호출 50건 더 확인' }))
    await view.findByText('#1 · studio revision')
    await waitFor(() => expect(limits).toContain(100))
    const before = { limits: [...limits], originals: [...originals] }
    const change = (connected: boolean) => {
      const studio = { ...github, state: { kind: 'off' } } as const
      vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper: new Map([
        ['studio', connected ? [studio] : []], ['art', [github, notion]], ['offline', [github]],
      ]) }))
      view.rerender(html`<${route} />`)
    }
    change(true)
    await view.findByText('현재 꺼짐')
    expect(view.getAllByRole('article')).toHaveLength(1)
    expect(view.getByText('#1 · studio revision')).toBeTruthy()
    expect({ limits, originals }).toEqual(before)
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    await waitFor(() => expect(limits.length).toBeGreaterThan(before.limits.length))
    expect(limits.slice(before.limits.length).every(limit => limit === 100)).toBe(true)
    await view.findByText('#1 · studio revision')
    change(false)
    await view.findByText('#1 · art revision')
    expect(view.queryByText('#1 · studio revision')).toBeNull()
  })

  it('keeps partial roster coverage after a single Keeper update and never treats a partial empty list as complete', async () => {
    const { calls } = network({ truncated: true })
    resetRouterForTests('/keepers?view=connectors')
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    await act(async () => { await loadKeeperRosterSource('listing', 'manual', 'studio') })
    const { roster } = readKeeperRosterSources()
    expect(roster).toMatchObject({ kind: 'value', data: { truncated: true, total: keepers.length + 1 } })
    expect(view.getByText(/Keeper 목록 일부/)).toBeTruthy()
    const before = calls.length
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper: new Map() }))
    view.rerender(html`<${route} />`)
    expect(view.getByText(/Keeper 목록 일부/)).toBeTruthy()
    expect(calls).toHaveLength(before)
  })

  it('drops the previous observer’s results even when names, services, account and execution ids are the same', async () => {
    const { instance, calls } = network()
    resetRouterForTests('/keepers?view=connectors')
    const view = render(html`<${route} />`)
    await view.findByText('#1 · art revision')
    instance.id = 'two'
    await act(async () => {
      await loadKeeperRosterSource('listing', 'manual')
      await loadKeeperRosterSource('turns', 'manual')
    })
    await view.findByText('#1 · art revision v2')
    expect(view.queryByText('#1 · art revision')).toBeNull()
    expect(calls.filter(name => name === 'art')).toHaveLength(2)
  })

  it('does not retain calls on a different account or open a private trail for a worker', async () => {
    const { calls } = network()
    resetRouterForTests('/keepers?view=connectors')
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    const before = calls.length
    act(() => {
      authSession.value = makeSignedInSession({ role: 'worker', accountId: 'next' })
      bumpSessionEpoch()
    })
    await waitFor(() => expect(view.queryByText('#1 · studio revision')).toBeNull())
    expect(view.queryByRole('button', { name: '커넥터 타임라인' })).toBeNull()
    expect(calls).toHaveLength(before)
  })
})
