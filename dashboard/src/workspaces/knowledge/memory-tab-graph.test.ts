// @vitest-environment jsdom

import { act, fireEvent, within, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import * as clipboard from '../../components/common/copyable-code'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { rereadMountedViews } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests, setTimeWindow, timeWindow, type TimeWindow } from '../../core/time-window'
import { navigate, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isWorldMemoryGraphql, worldMemoryGraphqlBody } from '../../test-support/world-memory-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import * as memoryDependencyLayout from './memory-dependency-layout'
import { MemoryTab } from './memory-tab'
import * as graphModel from './memory-graph-model'

vi.mock('pele/lazy', () => ({
  renderAsync: vi.fn(async () => ({
    svg: '<svg xmlns="http://www.w3.org/2000/svg"><text>world</text></svg>',
    type: 'flowchart',
  })),
}))

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function stubWorldFlowCanvas() {
  const blankCtx = (): CanvasRenderingContext2D =>
    new Proxy({ measureText: (text: string) => ({ width: text.length * 7 }) } as Record<string | symbol, unknown>, {
      get: (target, key) => target[key] ?? (() => undefined),
      set: (target, key, value) => { target[key] = value; return true },
    }) as unknown as CanvasRenderingContext2D
  class StubPath2D {
    moveTo() {}
    lineTo() {}
    rect() {}
    arc() {}
    closePath() {}
    addPath() {}
  }
  vi.stubGlobal('matchMedia', () => ({ matches: false, addEventListener() {}, removeEventListener() {} }))
  vi.stubGlobal('Path2D', StubPath2D)
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => blankCtx())
}

const DIRECT_PEERS_PATH = '/api/v1/keeper-relationships/direct-request-peers'
const PRIVATE_COMPARE = '두 Keeper의 비공개 직접 요청'

function stubDirectPicker(
  publicKeepers: readonly string[],
  peers: () => readonly string[] | Promise<readonly string[]>,
  readRequest: () => { state: 'Running' | 'Succeeded'; settled_at: number | null } =
    () => ({ state: 'Running', settled_at: null }),
) {
  const roster = vi.fn(peers)
  const requests = vi.fn()
  const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_796_200_000 }
  const claims = publicKeepers.map((keeper) => ({
    claim_id: keeper, claim: `Public claim from ${keeper}`, category: 'fact',
    stage: 'canonical', supporting_keepers: [keeper],
  }))
  globalThis.fetch = vi.fn<typeof fetch>(async (input) => {
    const url = new URL(String(input), window.location.origin)
    if (url.pathname === DIRECT_PEERS_PATH) {
      return jsonResponse({ schema: 'masc.keeper_direct_request_peers.v1', keepers: await roster() })
    }
    const receiver = url.pathname.match(/^\/api\/v1\/keepers\/([^/]+)\/chat\/direct-requests$/u)?.[1]
    if (receiver) {
      const peer = url.searchParams.get('peer')
      requests(receiver, peer)
      return jsonResponse({
        schema: 'masc.keeper_direct_requests.v1', receiver, peer, next_cursor: null,
        requests: [{ operation_id: `from-${peer}-to-${receiver}`, created_at: 1_796_200_000, ...readRequest() }],
      })
    }
    if (isWorldMemoryGraphql(input)) {
      return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: { source: 'world_memory_db', ledger_state: 'available', claims } }))
    }
    return jsonResponse({ ...envelope, data: { range: { window: url.searchParams.get('window') }, revisions: [] } })
  })
  return { requests, roster }
}

/** The period is picked in the top bar, for every screen at once. */
const pickPeriod = (window: TimeWindow) => act(() => setTimeWindow(window))

async function openDive(container: HTMLDivElement) {
  fireEvent.click(await within(container).findByRole('button', { name: '관계와 상세' }))
}

async function renderDive(container: HTMLDivElement) {
  render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
  await openDive(container)
}

async function openKeeperComparison(container: HTMLDivElement) {
  const view = within(container)
  fireEvent.click(await view.findByRole('tab', { name: '관계도' }))
  fireEvent.click(await view.findByRole('button', { name: '두 Keeper 비교' }))
  return within(await view.findByRole('region', { name: '두 Keeper 비교' }))
}

function chooseComparisonKeeper(view: ReturnType<typeof within>, label: string, name: string) {
  const select = view.getByRole('combobox', { name: label }) as HTMLSelectElement
  select.value = name
  select.dispatchEvent(new Event('change', { bubbles: true }))
}

function keeperOptionValues(view: ReturnType<typeof within>, label = '첫 번째 Keeper') {
  const select = view.getByRole('combobox', { name: label }) as HTMLSelectElement
  return [...select.options]
    .map(({ value }) => value).filter(Boolean)
}

describe('knowledge/memory-tab multi-node graph and structured diffs', () => {
  let container: HTMLDivElement
  const origFetch = globalThis.fetch
  const origLocation = window.location.href

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resourceCache.clearAll()
    resetTimeWindowForTests()
    authSession.value = makeSignedInSession({ role: 'admin', workspaceId: 'ws-default' })
  })

  afterEach(() => {
    render(null, { container })
    resetRouterForTests()
    container.remove()
    globalThis.fetch = origFetch
    history.replaceState(null, '', origLocation)
    resetRouterForTests()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('reads changes per claim and opens its exact map or recorded version on demand', async () => {
    stubWorldFlowCanvas()
    vi.spyOn(Element.prototype, 'clientWidth', 'get').mockReturnValue(1100)
    vi.spyOn(Element.prototype, 'clientHeight', 'get').mockReturnValue(600)
    const prepareGraph = vi.spyOn(graphModel, 'prepareWorldRelationGraph')
    const envelope = { schema_version: 1, instance_id: 'test', generated_at_unix: 1000 }
    const change = (id: string, seq: number, claim: string, previous?: string) => ({
      fact_id: id, seq, claim_text: claim, before_text: previous, ts: seq, author_keeper: 'writer',
    })
    const world = { source: 'world_memory_db', ledger_state: 'available', claims: [
      { claim_id: 'stable', claim: 'Active shared text', supporting_keepers: ['alpha', 'beta'] },
      { claim_id: 'same-text', claim: 'Active shared text', supporting_keepers: ['alpha'] },
    ] }
    globalThis.fetch = vi.fn<typeof fetch>(async input => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: world }))
      return jsonResponse({ ...envelope, data: {
        range: { window: url.searchParams.get('window') },
        updated: [change('stable', 4, 'Latest revision', 'Earlier wording'), change('stable', 3, 'Earlier wording')],
        retracted: [change('retired', 5, 'Withdrawn claim')],
        added: [change('same-text', 2, 'Active shared text')],
      } })
    })
    render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    const reading = within(await view.findByRole('region', { name: '공유 기억 읽기' }))
    const titles = () => reading.getAllByRole('heading', { level: 2 }).map(h => h.textContent)
    await reading.findByRole('heading', { name: 'Latest revision' })
    expect(titles()).toEqual(['Withdrawn claim', 'Latest revision', 'Active shared text'])
    expect(prepareGraph).not.toHaveBeenCalled()
    const withdrawn = reading.getByRole('heading', { name: 'Withdrawn claim' }).closest('li')!
    expect(within(withdrawn).queryByRole('button', { name: '이 기억의 관계' })).toBeNull()
    fireEvent.click(within(withdrawn).getByRole('button', { name: '변경 원문' }))
    const history = await view.findByRole('region', { name: '공유 기억 연대기' })
    await vi.waitFor(() => expect(history.querySelector('[aria-current="true"]')?.textContent).toContain('Withdrawn claim'))
    fireEvent.click(view.getByRole('button', { name: '← 기억 목록으로' }))
    fireEvent.click(reading.getByRole('button', { name: '변화가 잦은 기억' }))
    expect(titles()).toEqual(['Latest revision', 'Withdrawn claim'])
    const revised = within(reading.getByRole('heading', { name: 'Latest revision' }).closest('li')!)
    expect(revised.getByText('Earlier wording', { exact: false })).toBeTruthy()
    const toMap = revised.getByRole('button', { name: '이 기억의 관계' })
    fireEvent.click(toMap)
    await vi.waitFor(() => expect(view.getByTestId('mg-inspector').textContent).toContain('Active shared text'))
    expect(prepareGraph).toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '← 기억 목록으로' }))
    await vi.waitFor(() => expect(document.activeElement).toBe(toMap))
    expect(titles()[0]).toBe('Latest revision')
    fireEvent.click(reading.getByRole('button', { name: '현재 참여 Keeper순' }))
    expect(titles()).toEqual(['Active shared text', 'Active shared text'])
    expect(reading.getByText('현재 참여 2명 · alpha, beta')).toBeTruthy()
  })

  it('asks how the sorting went with every reading, also one that finds the same memories', async () => {
    stubWorldFlowCanvas()
    const world = { schema_version: 1, instance_id: 'test', generated_at_unix: 1000, data: {
      source: 'world_memory_db', ledger_state: 'available',
      claims: [{ claim_id: 'stable', claim: 'Active shared text' }], edges: [],
    } }
    let classification: Record<string, string> = { kind: 'host_failed', detail: 'the ledger is locked' }
    globalThis.fetch = vi.fn<typeof fetch>(async input => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody(world))
      if (url.pathname === '/api/v1/dashboard/workspace-memory-curator') return jsonResponse({ owner: {
        pending: false, set_aside: 0, activity: { kind: 'waiting' },
        last_pass: { ended_at: '2026-12-28T00:01:00Z', outcome: { kind: 'ended', classification } },
      } })
      return jsonResponse({ ...world, data: { range: { window: url.searchParams.get('window') } } })
    })
    await renderDive(container)
    const view = within(container)
    await view.findByText(/the ledger is locked/)
    classification = { kind: 'drained' }
    rereadMountedViews()
    await vi.waitFor(() => expect(view.queryByText(/the ledger is locked/)).toBeNull())
  })

  it('ranks recorded support changes on an existing claim and opens the exact legacy record', async () => {
    const envelope = { schema_version: 1, instance_id: 'test', generated_at_unix: 1000 }
    const change = (id: string, claim: string, seq: number) => ({
      claim_id: id, fact_id: 'claim:' + id, claim_text: claim, seq, ts: seq,
    })
    globalThis.fetch = vi.fn<typeof fetch>(async input => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
        source: 'world_memory_db', ledger_state: 'available', claims: [], edges: [],
      } }))
      return jsonResponse({ ...envelope, data: {
        range: { window: url.searchParams.get('window') },
        added: [
          { ...change('fresh', '처음 등록한 문장', 5), payload: { kind: 'claim_created' } },
          { ...change('supported', '공유된 문장', 4), payload: { kind: 'claim_joined' } },
        ],
        updated: [{ ...change('supported', '공유된 문장', 2), after: { kind: 'claim_shrank' } }],
      } })
    })
    render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    const reading = within(await view.findByRole('region', { name: '공유 기억 읽기' }))
    await reading.findByRole('heading', { name: '처음 등록한 문장' })
    fireEvent.click(reading.getByRole('button', { name: '변화가 잦은 기억' }))
    expect(reading.queryByRole('heading', { name: '처음 등록한 문장' })).toBeNull()
    const row = within(reading.getByRole('heading', { name: '공유된 문장' }).closest('li')!)
    expect(row.getByText('이 기간에 기록된 변화 2건')).toBeTruthy()
    expect(row.getByText(/지지 추가/)).toBeTruthy()
    fireEvent.click(row.getByRole('button', { name: /기록 2건/ }))
    const previous = row.getByText(/지지 감소/).closest('li')!
    fireEvent.click(within(previous).getByRole('button', { name: '변경 원문' }))
    const chronology = await view.findByRole('region', { name: '공유 기억 연대기' })
    await vi.waitFor(() => expect(chronology.querySelector('[aria-current="true"]')?.textContent).toContain('지지 감소'))
  })

  it.each([
    {
      source: 'legacy changes without a readable timestamp',
      diff: { unparseable_timestamps: 3 },
      notice: '시각을 확인할 수 없는 변경 3건은 기간 조회에서 제외됐습니다.',
    },
    {
      source: 'a recorded public relation with a retired endpoint',
      diff: { revisions: [{ rev: 8, op: 'edge_added', fact_id: 'retired-endpoint-id', recorded_at: '2026-12-01T06:00:00Z' }] },
      notice: '이 기간의 공개 관계 추가 1건은 연결된 기억의 원문을 확인할 수 없습니다.',
    },
  ])('shows partial history in the reading list for $source', async ({ diff, notice }) => {
    const envelope = { schema_version: 1, instance_id: 'test', generated_at_unix: 1000 }
    globalThis.fetch = vi.fn<typeof fetch>(async input => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
        source: 'world_memory_db', ledger_state: 'available', claims: [], edges: [],
      } }))
      const period = url.searchParams.get('window')
      const added = period === '7d' ? [{ fact_id: 'earlier', claim_text: '지난주에 기록한 문장', seq: 1, ts: 10 }] : []
      return jsonResponse({ ...envelope, data: { ...diff, range: { window: period }, added } })
    })
    render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const reading = within(await within(container).findByRole('region', { name: '공유 기억 읽기' }))
    await reading.findByText(notice)
    expect(reading.getByText('확인 가능한 변경 기록에서 이 조건에 맞는 기억을 찾지 못했습니다.')).toBeTruthy()
    expect(reading.queryByText(/공유 기억의 변화가 없습니다/)).toBeNull()
    fireEvent.click(reading.getByRole('button', { name: '변화가 잦은 기억' }))
    expect(reading.getByText(notice)).toBeTruthy()
    expect(reading.queryByText(/공개 관계 추가가 없습니다/)).toBeNull()
    fireEvent.click(reading.getByRole('button', { name: '최근 변화' }))
    pickPeriod('7d')
    await reading.findByRole('heading', { name: '지난주에 기록한 문장' })
    expect(reading.getByText(notice)).toBeTruthy()
    expect(container.textContent).not.toContain('retired-endpoint-id')
  })

  it('opens the latest World link, keeps current and linked revisions distinct, and refuses unrelated history', async () => {
    stubWorldFlowCanvas()
    resetRouterForTests('/knowledge/memory?claim=wf-first')
    const envelope = { schema_version: 1, instance_id: 'world', generated_at_unix: 1_796_200_000 }
    const current = { claim_id: 'wf-linked', claim: 'Current calibration', revision: 3, stage: 'canonical' }
    const historical = 'Historic calibration'
    const original = 'Original calibration'
    const differentWindowText = 'Different text in a period result'
    let blockedLookup: Promise<void> | undefined
    const request = vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
        source: 'world_memory_db', ledger_state: 'available', claims: [current],
      } }))
      const period = url.searchParams.get('window')
      const seq = period ? 37 : Number(url.searchParams.get('from_rev'))
      if (!period && (seq === 37 || seq === 36) && blockedLookup) await blockedLookup
      const text = period === '7d' ? differentWindowText : seq === 36 ? original : historical
      return jsonResponse({ ...envelope, data: { source: 'world_memory_db', range: { window: url.searchParams.get('window') },
        updated: seq ? [{ seq, fact_id: current.claim_id, claim_id: current.claim_id, claim_text: text,
          recorded_at: '2026-12-02T09:00:00Z', after: { seq, target_id: current.claim_id,
            evidence: { kind: 'fact', current: { revision: period === '7d' || seq === 36 ? 1 : 2, claim: text, lifecycle: 'canonical' } } } }] : [],
      } })
    })
    globalThis.fetch = request
    render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    navigate('/knowledge/memory?claim=wf-linked&claim_revision=2&claim_seq=37')
    const view = within(container)
    const link = () => within(view.getByRole('region', { name: '연결된 공유 기억' }))
    expect(await vi.waitFor(() => link().getByText('현재 지도 · 버전 3'))).toBeDefined()
    expect(link().getByText('링크 버전 2')).toBeDefined()
    expect(request.mock.calls.some(([url]) => String(url).includes('from_rev'))).toBe(false)
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    const record = await view.findByRole('region', { name: '연결된 변경 기록' })
    expect(within(record).getByText(historical)).toBeDefined()
    expect(within(record).getByText('r37')).toBeDefined()
    const exactReads = () => request.mock.calls.filter(([url]) => String(url).includes('from_rev')).map(([url]) => url)
    expect(exactReads()).toEqual([])

    pickPeriod('7d')
    // The reading list stays in the DOM while the dive is open; read the dive's chronology.
    const mismatchedRow = await within(await view.findByRole('region', { name: '공유 기억 연대기' }))
      .findByText(differentWindowText)
    expect(mismatchedRow.closest('.wc-entry')?.getAttribute('aria-current')).toBeNull()
    expect(within(record).getByText(historical).closest('.wc-entry')?.getAttribute('aria-current')).toBe('true')
    expect(within(record).getByText(historical)).toBeDefined()
    expect(within(record).queryByText(differentWindowText)).toBeNull()
    pickPeriod('24h')
    await vi.waitFor(() => expect(view.queryByText(differentWindowText)).toBeNull())

    resourceCache.invalidateKey(`kn:memory:diff:${timeWindow.peek()}`)
    await vi.waitFor(() => expect(resourceCache.observe(`kn:memory:diff:${timeWindow.peek()}`).value).toMatchObject({ stale: true }))
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    await vi.waitFor(() => expect(exactReads()).toEqual(['/api/v1/memory/diff?scope=world&from_rev=37&to_rev=37']))
    await link().findByRole('button', { name: '연결된 변경 열기' })
    let finishLookup = () => {}
    blockedLookup = new Promise((resolve) => { finishLookup = resolve })
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    await link().findByRole('button', { name: '변경 기록을 불러오는 중…' })
    const pendingRequest = request.mock.calls.at(-1)
    fireEvent.click(link().getByRole('button', { name: '현재 지도 열기' }))
    expect(pendingRequest?.[1]?.signal?.aborted).toBe(true)
    await view.findByRole('tab', { name: '관계도', selected: true })
    await act(async () => { finishLookup() })
    expect(view.getByRole('tab', { name: '관계도', selected: true })).toBeDefined()

    navigate('/knowledge/memory?claim=wf-linked&claim_revision=1&claim_seq=36')
    await view.findByText('링크 버전 1')
    blockedLookup = new Promise((resolve) => { finishLookup = resolve })
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    await link().findByRole('button', { name: '변경 기록을 불러오는 중…' })
    const categoryTab = view.getByRole('tab', { name: '카테고리' })
    categoryTab.focus()
    fireEvent.click(categoryTab)
    await view.findByRole('tab', { name: '카테고리', selected: true })
    finishLookup()
    await view.findByText(original, { selector: 'strong' })
    await act(async () => {})
    expect(view.getByRole('tab', { name: '카테고리', selected: true })).toBe(document.activeElement)
    fireEvent.click(view.getByRole('tab', { name: '연대기' }))
    expect(within(await view.findByRole('region', { name: '연결된 변경 기록' })).getByText(original)).toBeDefined()

    navigate('/knowledge/memory')
    await vi.waitFor(() => expect(view.queryByRole('region', { name: '연결된 변경 기록' })).toBeNull())
    expect(view.queryByRole('region', { name: '연결된 공유 기억' })).toBeNull()

    const worldReads = () => request.mock.calls.filter(([url]) => isWorldMemoryGraphql(url)).length
    const previousWorldReads = worldReads()
    resourceCache.invalidateKey('kn:memory:world')
    navigate('/knowledge/memory?claim=wf-retired&claim_revision=1&claim_seq=12')
    await view.findByTestId('world-memory-link-unavailable')
    expect(worldReads()).toBe(previousWorldReads + 1)
    expect(view.queryByRole('region', { name: '연결된 변경 기록' })).toBeNull()
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    expect(await link().findByText('공개 변경 기록에서 이 버전을 확인할 수 없습니다.')).toBeDefined()
    expect(view.queryByRole('region', { name: '연결된 변경 기록' })).toBeNull()
    fireEvent.click(link().getByRole('button', { name: '연결된 공유 기억 닫기' }))
    expect(view.queryByRole('region', { name: '연결된 공유 기억' })).toBeNull()
  })

  it('keeps the reply origin independent of the visited memory and its pending history', async () => {
    stubWorldFlowCanvas()
    resetRouterForTests('/knowledge/memory?claim=wf-origin&claim_revision=2&claim_seq=42')
    const envelope = { schema_version: 1, instance_id: 'world', generated_at_unix: 1_796_200_000 }
    const origin = { claim_id: 'wf-origin', claim: 'Current reply source', revision: 3, stage: 'canonical' }
    const neighbor = { claim_id: 'wf-neighbor', claim: 'Related observation', revision: 1, stage: 'canonical' }
    let currentRevision = origin.revision
    let historyReads = 0
    let releaseHistory = () => {}
    let historyPending = new Promise<void>((resolve) => { releaseHistory = resolve })
    globalThis.fetch = vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
        source: 'world_memory_db', ledger_state: 'available', claims: [{ ...origin, revision: currentRevision }, neighbor],
        edges: [{ from_fact_id: origin.claim_id, to_fact_id: neighbor.claim_id, kind: 'refines', created_seq: 50 }],
      } }))
      if (url.pathname === '/api/v1/dashboard/workspace-memory-curator') return jsonResponse({ owner: null })
      const period = url.searchParams.get('window')
      if (period) return jsonResponse({ ...envelope, data: { source: 'world_memory_db', range: { window: period } } })
      historyReads += 1
      await historyPending
      return jsonResponse({ ...envelope, data: { source: 'world_memory_db', updated: [{ seq: 42,
        fact_id: origin.claim_id, claim_id: origin.claim_id, claim_text: 'Reply source wording',
        recorded_at: '2026-12-02T09:00:00Z', after: { seq: 42, target_id: origin.claim_id,
          evidence: { kind: 'fact', current: { revision: 2, claim: 'Reply source wording', lifecycle: 'canonical' } } },
      }] } })
    })
    render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    const rail = await view.findByRole('region', { name: '연결된 공유 기억' })
    const link = within(rail)
    const inspector = () => within(view.getByTestId('mg-inspector'))
    const followNeighbor = () => fireEvent.click(inspector().getByRole('button', { name: /Related observation/ }))
    await view.findByTestId('mg-inspector')
    expect(inspector().getByRole('button', { name: '답변에 쓰인 기억 보기' }).textContent).toContain('버전 2')

    fireEvent.click(link.getByRole('button', { name: '연결된 변경 열기' }))
    await link.findByRole('button', { name: '변경 기록을 불러오는 중…' })
    followNeighbor()
    expect(await inspector().findByRole('heading', { name: neighbor.claim })).toBeDefined()
    expect(inspector().queryByRole('button', { name: '답변에 쓰인 기억 보기' })).toBeNull()
    fireEvent.click(inspector().getByRole('button', { name: '답변의 원래 기억 보기' }))
    expect(document.activeElement).toBe(rail)
    fireEvent.click(view.getByRole('tab', { name: '카테고리' }))
    releaseHistory()
    await link.findByRole('button', { name: '연결된 변경 열기' })
    expect(view.getByRole('tab', { name: '카테고리', selected: true })).toBeDefined()
    expect(link.getByText('현재 지도 · 버전 3')).toBeDefined()
    expect(link.getByText(origin.claim)).toBeDefined()
    expect(link.queryByText(neighbor.claim)).toBeNull()
    fireEvent.click(view.getByRole('tab', { name: '연대기' }))
    const verified = within(await view.findByRole('region', { name: '연결된 변경 기록' })).getByText('Reply source wording')
    expect(verified.closest('.wc-entry')?.getAttribute('aria-current')).toBeNull()
    expect(within(view.getByRole('group', { name: '현재 선택' })).getByText(neighbor.claim)).toBeDefined()
    fireEvent.click(link.getByRole('button', { name: '현재 지도 열기' }))
    await view.findByTestId('mg-inspector')
    await inspector().findByRole('heading', { name: origin.claim })
    followNeighbor()
    await inspector().findByRole('heading', { name: neighbor.claim })

    historyPending = new Promise<void>((resolve) => { releaseHistory = resolve })
    fireEvent.click(link.getByRole('button', { name: '연결된 변경 열기' }))
    await vi.waitFor(() => expect(historyReads).toBe(2))
    currentRevision = 4
    rereadMountedViews()
    await link.findByText('현재 지도 · 버전 4')
    const graphTab = view.getByRole('tab', { name: '관계도', selected: true })
    graphTab.focus()
    releaseHistory()
    const retry = await link.findByRole('button', { name: '연결된 변경 다시 조회' })
    expect(link.getByRole('status').textContent).toContain('지도가 갱신되었습니다')
    expect(inspector().getByRole('heading', { name: neighbor.claim })).toBeDefined()
    expect(document.activeElement).toBe(graphTab)
    fireEvent.click(view.getByRole('tab', { name: '연대기' }))
    expect(view.queryByRole('region', { name: '연결된 변경 기록' })).toBeNull()
    fireEvent.click(retry)
    expect(within(await view.findByRole('region', { name: '연결된 변경 기록' })).getByText('Reply source wording')).toBeDefined()
    expect(historyReads).toBe(3)
    fireEvent.click(link.getByRole('button', { name: '현재 지도 열기' }))
    await inspector().findByRole('heading', { name: origin.claim })
    followNeighbor()
    await inspector().findByRole('heading', { name: neighbor.claim })

    const dismiss = link.getByRole('button', { name: '연결된 공유 기억 닫기' })
    dismiss.focus()
    fireEvent.click(dismiss)
    expect(view.queryByRole('region', { name: '연결된 공유 기억' })).toBeNull()
    expect(inspector().getByRole('heading', { name: neighbor.claim })).toBeDefined()
    expect(document.activeElement).toBe(view.getByRole('tab', { name: '관계도', selected: true }))
  })

  it('draws the map only when opened, and keeps it until the shared memories change', async () => {
    stubWorldFlowCanvas()
    const drawMap = vi.spyOn(memoryDependencyLayout, 'layoutMemoryDependencies')
    let failedWriters = 0
    const claims = [
      { claim_id: 'wf-source', claim: 'Measured calibration', stage: 'canonical' },
      { claim_id: 'wf-result', claim: 'Recorded adjustment', stage: 'canonical' },
    ]
    const envelope = { schema_version: 1, instance_id: 'world-demand', generated_at_unix: 1_796_200_000 }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
          source: 'world_memory_db', ledger_state: 'available', claims,
          edges: [{ from_fact_id: 'wf-result', to_fact_id: 'wf-source', kind: 'refines', created_seq: 42 }],
          librarian_writers: { writers: 'running', error: failedWriters, warn: 0, keepers: [] },
        } }))
      }
      return jsonResponse({ ...envelope, data: { source: 'world_memory_db', range: { window: url.searchParams.get('window') } } })
    })
    await renderDive(container)
    const view = within(container)
    const openTab = async (name: string) => fireEvent.click(await view.findByRole('tab', { name }))
    expect(await view.findByRole('tab', { name: '연대기', selected: true })).toBeDefined()
    await openTab('카테고리')
    await view.findByRole('button', { name: /Measured calibration · 관계도에서 보기/ })
    await openTab('관계 행렬')
    await view.findByRole('region', { name: '관계 행렬' })
    // One switch above picks the period for every view; none has a picker of its own.
    expect(view.getAllByRole('radio').map((radio) => radio.closest('[data-testid]')?.getAttribute('data-testid')))
      .toEqual(['period-switch', 'period-switch', 'period-switch'])
    expect(drawMap).not.toHaveBeenCalled()

    await openTab('관계도')
    await view.findByTestId('mg-edge')
    const firstMapCalls = drawMap.mock.calls.length
    expect(firstMapCalls).toBeGreaterThan(0)
    await openTab('연대기')
    await openTab('관계도')
    await view.findByTestId('mg-edge')
    expect(drawMap).toHaveBeenCalledTimes(firstMapCalls)

    const readAgain = async () => {
      failedWriters += 1
      rereadMountedViews()
      await vi.waitFor(() => expect(resourceCache.observe('kn:memory:world').value)
        .toMatchObject({ stale: false, data: { world: { writersErrorCount: failedWriters } } }))
    }
    await readAgain()
    expect(drawMap).toHaveBeenCalledTimes(firstMapCalls)
    claims.push({ claim_id: 'wf-new', claim: 'Second adjustment', stage: 'canonical' })
    await readAgain()
    await vi.waitFor(() => expect(drawMap.mock.calls.length).toBeGreaterThan(firstMapCalls))
  })

  it('opens a linked public claim by exact ID and copies only its date window', async () => {
    stubWorldFlowCanvas()
    const published = {
      source: 'world_memory_db', ledger_state: 'available',
      claims: [
        { claim_id: 'wf-first', claim: '같은 문장의 기억', category: 'fact', stage: 'canonical' },
        { claim_id: 'wf-second', claim: '같은 문장의 기억', category: 'decision', stage: 'canonical' },
      ],
    }
    const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_796_200_000 }
    let releaseWorld: (() => void) | undefined
    const world = new Promise<void>((resolve) => { releaseWorld = resolve })
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) {
        await world
        return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: published }))
      }
      return jsonResponse({ ...envelope, data: { range: { window: url.searchParams.get('window') }, revisions: [] } })
    })
    globalThis.fetch = fetchMock
    history.replaceState(null, '', '/dashboard/?token=discard-me')
    setTimeWindow('7d')
    navigate('/knowledge/memory?claim=wf-second')
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    expect(view.queryByTestId('world-memory-link-unavailable')).toBeNull()
    releaseWorld?.()
    await view.findByRole('group', { name: '현재 선택' })
    fireEvent.click(await view.findByRole('button', { name: '기억 링크 복사' }))
    const link = new URL(copy.mock.calls[0]?.[0] ?? '')
    expect(link.pathname).toBe('/dashboard/')
    expect(link.hash).toBe('#/knowledge/memory?claim=wf-second')
    expect(link.search).toBe('?win=7d')

    const requestCount = fetchMock.mock.calls.length
    navigate('/knowledge/memory?claim=wf-missing')
    await view.findByTestId('world-memory-link-unavailable')
    await vi.waitFor(() => expect(view.queryByRole('group', { name: '현재 선택' })).toBeNull())
    expect(fetchMock).toHaveBeenCalledTimes(requestCount)
  })

  it('uses only published Keeper contributions for a keeper link', async () => {
    stubWorldFlowCanvas()
    stubDirectPicker(['atlas', 'moss'], () => [])
    navigate('/knowledge/memory')
    render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await within(container).findAllByText('Public claim from atlas')
    render(null, { container })

    navigate('/knowledge/memory?keeper=atlas')
    render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    const scope = await view.findByTestId('world-memory-linked-keeper')
    expect(scope.textContent).toContain('공개 기여 1건')
    expect(view.getByRole('tab', { name: '관계도' }).getAttribute('aria-selected')).toBe('true')
    expect(view.queryByRole('group', { name: '현재 선택' })).toBeNull()
    fireEvent.click(view.getByRole('tab', { name: '연대기' }))
    expect(view.queryByTestId('world-memory-linked-keeper')).toBeNull()
    navigate('/knowledge/memory?keeper=moss')
    await vi.waitFor(() => {
      expect(view.getByRole('tab', { name: '관계도' }).getAttribute('aria-selected')).toBe('true')
      expect(view.getByTestId('world-memory-linked-keeper').textContent).toContain('공개 기여 1건')
    })
    navigate('/knowledge/memory?keeper=unlisted')
    expect((await view.findByTestId('world-memory-link-unavailable')).textContent)
      .toContain('공유 기억 기여가 없습니다')
  })

  it('pages and searches bundle filters while preserving selections outside the current page', async () => {
    stubWorldFlowCanvas()
    const claims = Array.from({ length: 14 }, (_, index) => {
      const number = String(index).padStart(2, '0')
      return { claim_id: `wf-${number}`, claim: `Bundle ${number}`, category: 'fact', stage: 'canonical' }
    })
    let snapshotClaims = claims
    const envelope = { schema_version: 1, instance_id: 'world', generated_at_unix: 1_796_200_000 }
    globalThis.fetch = vi.fn<typeof fetch>(async (input) => {
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
        source: 'world_memory_db', ledger_state: 'available', claims: snapshotClaims,
      } }))
      return jsonResponse({ ...envelope, data: { scope: { kind: 'world' }, revisions: [] } })
    })
    await renderDive(container)
    const view = within(container)
    fireEvent.click(await view.findByRole('tab', { name: '관계도' }))
    const trigger = await view.findByTestId('world-scope-bundles')
    fireEvent.click(trigger)

    const choices = () => within(view.getByTestId('world-scope-bundles-choices'))
    const search = view.getByRole('searchbox', { name: '기억 묶음 검색' })
    fireEvent.click(choices().getByRole('button', { name: /^Bundle 00/ }))
    const pages = within(view.getByRole('navigation', { name: '기억 묶음 페이지' }))
    fireEvent.click(pages.getByRole('button', { name: '다음' }))
    expect(choices().queryByRole('button', { name: /^Bundle 00/ })).toBeNull()
    expect(choices().getByRole('button', { name: /^Bundle 08/ })).toBeDefined()
    fireEvent.input(search, { target: { value: ' BUNDLE 13 ' } })
    const last = choices().getByRole('button', { name: /^Bundle 13/ })
    expect(choices().getAllByRole('button')).toEqual([last])
    fireEvent.click(last)
    expect(view.getByTestId('world-scope-match-count').textContent).toContain('직접 일치 2건')
    const selectedOnly = view.getByRole('button', { name: /선택한 항목만/ })
    fireEvent.click(selectedOnly)
    expect(choices().getAllByRole('button', { pressed: true })).toEqual([
      choices().getByRole('button', { name: /^Bundle 00/ }), choices().getByRole('button', { name: /^Bundle 13/ }),
    ])
    fireEvent.click(choices().getByRole('button', { name: /^Bundle 13/ }))
    expect(document.activeElement).toBe(selectedOnly)
    expect(view.getByTestId('world-scope-match-count').textContent).toContain('직접 일치 1건')
    fireEvent.keyDown(selectedOnly, { key: 'Escape' })
    expect(view.queryByTestId('world-scope-bundles-choices')).toBeNull()
    expect(document.activeElement).toBe(trigger)
    fireEvent.click(trigger)
    expect(choices().getByRole('button', { name: /^Bundle 00/, pressed: true })).toBeDefined()

    let toggle = view.getByRole('button', { name: /선택한 항목만/ })
    fireEvent.click(toggle)
    fireEvent.click(choices().getByRole('button', { name: /^Bundle 00/, pressed: true }))
    expect(document.activeElement).toBe(toggle)
    fireEvent.click(toggle)
    expect(view.queryByRole('button', { name: /선택한 항목만/ })).toBeNull()
    expect(document.activeElement).toBe(view.getByRole('searchbox', { name: '기억 묶음 검색' }))

    fireEvent.click(choices().getByRole('button', { name: /^Bundle 00/, pressed: false }))
    toggle = view.getByRole('button', { name: /선택한 항목만/ })
    toggle.focus()
    fireEvent.click(toggle)
    snapshotClaims = claims.slice(0, 2)
    rereadMountedViews()
    await vi.waitFor(() => expect(view.queryByRole('searchbox', { name: '기억 묶음 검색' })).toBeNull())
    fireEvent.click(toggle)
    expect(view.queryByRole('button', { name: /선택한 항목만/ })).toBeNull()
    expect(document.activeElement).toBe(trigger)
    expect(trigger.getAttribute('aria-expanded')).toBe('true')

    snapshotClaims = claims
    rereadMountedViews()
    const reopenedSearch = await view.findByRole('searchbox', { name: '기억 묶음 검색' })
    reopenedSearch.focus()
    snapshotClaims = claims.slice(0, 2)
    rereadMountedViews()
    await vi.waitFor(() => expect(choices().getAllByRole('button')).toHaveLength(2))
    expect(document.activeElement).toBe(reopenedSearch)

    fireEvent.input(reopenedSearch, { target: { value: 'Bundle 01' } })
    expect(choices().getAllByRole('button')).toEqual([choices().getByRole('button', { name: /^Bundle 01/ })])
    fireEvent.input(reopenedSearch, { target: { value: '' } })
    expect(choices().getAllByRole('button')).toHaveLength(2)
    expect(document.activeElement).toBe(reopenedSearch)
    const nextChoice = choices().getByRole('button', { name: /^Bundle 00/ })
    nextChoice.focus()
    await vi.waitFor(() => expect(view.queryByRole('searchbox', { name: '기억 묶음 검색' })).toBeNull())
    expect(document.activeElement).toBe(nextChoice)
  })

  it('shows Librarian status without offering recovery on a shared-source server', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({
          source: 'world_memory_db',
          ledger_state: 'available',
          inventory: { claims_count: 0 },
          librarian_writers: { writers: 'running', error: 1, keepers: [{ keeper: 'atlas', state: 'stopped' }] },
        }))
      }
      return jsonResponse({
        schema_version: 1,
        instance_id: 'inst-1',
        generated_at_unix: 1_795_000_000,
        data: { range: { window: url.searchParams.get('window') }, added: [], updated: [], retracted: [] },
      })
    })
    globalThis.fetch = fetchMock

    await renderDive(container)
    const writersTab = () => [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')]
      .find((button) => button.textContent?.includes('Librarian Writers'))
    await vi.waitFor(() => expect(writersTab()).toBeDefined())
    writersTab()!.click()

    const writers = () => container.querySelector('section[aria-label="사서 기록기 상태 및 복구"]')
    await vi.waitFor(() => expect(writers()?.textContent).toContain('atlas'))
    expect(writers()?.textContent).toContain('조회 전용')
    expect([...writers()!.querySelectorAll('button')].some((button) => (
      button.textContent?.trim() === 'resume' || button.textContent?.trim() === '고급 복구…'
    ))).toBe(false)
    expect(fetchMock.mock.calls.some(([input]) => String(input).endsWith('/memory/act'))).toBe(false)
  })

  it('keeps the chronology period controls available when the current map and a history window fail', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(input instanceof Request ? input.url : input.toString(), window.location.origin)
      const win = url.searchParams.get('window')
      if (url.pathname !== '/api/v1/memory/diff' || win === '7d') {
        return jsonResponse({ error: 'store unavailable' }, 503)
      }
      return jsonResponse({
        schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_794_700_000,
        data: { range: { window: win }, added: [], updated: [], retracted: [] },
      })
    }) as typeof fetch

    await renderDive(container)
    const chronology = () => container.querySelector('[data-testid="world-memory-chronology"]')

    await vi.waitFor(() => expect(chronology()?.textContent).toContain('이 기간에 기록된 변경이 없습니다'))
    pickPeriod('7d')
    await vi.waitFor(() => expect(chronology()?.textContent).toContain('변경 기록을 불러오지 못했습니다'))
    pickPeriod('24h')
    await vi.waitFor(() => expect(chronology()?.textContent).toContain('이 기간에 기록된 변경이 없습니다'))
  })

  it('reports recorded changes whose source evidence is unavailable', async () => {
    const observed = {
      seq: 53, fact_id: 'wf-53', recorded_at: '2026-11-30T07:00:00Z',
      claim_text: 'Confirmed policy change',
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(input instanceof Request ? input.url : input.toString(), window.location.origin)
      if (url.pathname !== '/api/v1/memory/diff') return jsonResponse({ error: 'store unavailable' }, 503)
      const period = url.searchParams.get('window')
      return jsonResponse({
        schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_796_200_000,
        data: {
          range: { window: period },
          history: { missing_evidence: 2 },
          updated: period === '7d' ? [observed] : [],
        },
      })
    }) as typeof fetch

    await renderDive(container)
    const chronology = () => container.querySelector('[data-testid="world-memory-chronology"]')

    await vi.waitFor(() => {
      expect(chronology()?.textContent).toContain('원문 근거가 없는 변경 2건')
      expect(chronology()?.querySelector('.wc-empty')?.textContent).toContain('원문 근거를 확인할 수 없습니다')
    })
    expect(chronology()?.textContent).not.toContain('이 기간에 기록된 변경이 없습니다')

    pickPeriod('7d')
    await vi.waitFor(() => expect(chronology()?.textContent).toContain(observed.claim_text))
    expect(chronology()?.querySelector('.wc-header-detail')?.textContent).toContain('확인 가능한 변경 기록 1건')
    expect(chronology()?.textContent).toContain('원문 근거가 없는 변경 2건')
  })

  it('keeps the exact recorded revision when visiting the current map or narrowing the period', async () => {
    const older = {
      seq: 22, fact_id: 'wf-1', author_keeper: 'atlas', recorded_at: '2026-11-27T07:00:00Z',
      before_text: 'Required a second runtime', claim_text: 'Second runtime is optional',
    }
    const newer = {
      seq: 32, fact_id: 'wf-1', author_keeper: 'beta', recorded_at: '2026-12-02T07:00:00Z',
      claim_text: 'Use the current runtime policy',
    }
    let unsequenced = {
      fact_id: 'wf-1', recorded_at: '2026-11-26T07:00:00Z',
      claim_text: 'Imported runtime note',
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(input instanceof Request ? input.url : input.toString(), window.location.origin)
      const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_796_200_000 }
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
          source: 'world_memory_db', ledger_state: 'available',
          inventory: { claims_count: 1, facts_count: 1 },
          claims: [{
            claim_id: 'wf-1', claim: newer.claim_text, category: 'fact', stage: 'canonical',
            support_count: 1, supporting_keepers: ['beta'], has_source_bound: false,
            revision: 4, scope: 'workspace', facets: [],
          }],
          edges: [], active_conflicts: [],
        } }))
      }
      if (url.pathname === '/api/v1/memory/diff') {
        const window = url.searchParams.get('window')
        return jsonResponse({ ...envelope, data: {
          scope: { kind: 'world' }, range: { window },
          added: [], updated: window === '7d' ? [older, newer, unsequenced] : [newer], retracted: [],
        } })
      }
      return jsonResponse({ error: 'unexpected memory request' }, 404)
    }) as typeof fetch

    await renderDive(container)
    const chronology = () => container.querySelector('[data-testid="world-memory-chronology"]')
    const entry = (text: string) => [...(chronology()?.querySelectorAll('.wc-entry') ?? [])]
      .find((row) => row.querySelector('h6')?.textContent === text)
    const selected = () => chronology()?.querySelector('.wc-entry[aria-current="true"]')

    await vi.waitFor(() => expect(entry(newer.claim_text)).toBeDefined())
    pickPeriod('7d')
    await vi.waitFor(() => expect(entry(older.claim_text)).toBeDefined())
    expect(entry(older.claim_text)?.querySelector('details')?.textContent).toContain(older.before_text)
    expect(entry(newer.claim_text)?.querySelector('details')).toBeNull()
    entry(older.claim_text)!.querySelector<HTMLButtonElement>('button')!.click()
    const context = () => container.querySelector('[aria-label="현재 선택"]')
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain(newer.claim_text)
      expect(context()?.querySelector('strong')?.textContent).toBe(older.claim_text)
      expect(context()?.querySelector('time')?.getAttribute('datetime')).toBe(new Date(older.recorded_at).toISOString())
    })
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-chronology"]')!.click()
    await vi.waitFor(() => expect(selected()?.textContent).toContain('r22'))
    expect(entry(newer.claim_text)?.getAttribute('aria-current')).toBeNull()

    pickPeriod('24h')
    await vi.waitFor(() => expect(chronology()?.textContent).toContain('선택한 변경 (r22)이 현재 조회 결과에 없습니다.'))
    expect(entry(newer.claim_text)).toBeDefined()
    expect(selected()).toBeNull()
    pickPeriod('7d')
    await vi.waitFor(() => expect(selected()?.textContent).toContain('r22'))

    entry(unsequenced.claim_text)!.querySelector<HTMLButtonElement>('button')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-inspector"]')).not.toBeNull())
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-chronology"]')!.click()
    await vi.waitFor(() => expect(selected()?.textContent).toContain(unsequenced.claim_text))

    unsequenced = { ...unsequenced, claim_text: 'Different note from a fresh response' }
    rereadMountedViews()
    await vi.waitFor(() => {
      expect(entry(unsequenced.claim_text)).toBeDefined()
      expect(chronology()?.textContent).toContain('선택한 변경이 현재 조회 결과에 없습니다.')
    })
    expect(selected()).toBeNull()
    context()?.querySelector<HTMLButtonElement>('[aria-label="선택한 기억 또는 변경 지우기"]')?.click()
    await vi.waitFor(() => expect(context()).toBeNull())
    expect(document.activeElement).toBe(container.querySelector('[data-testid="mg-tab-chronology"]'))
  })

  it('opens the exact latest change of a recorded claim date while retaining the chronology scope', async () => {
    stubWorldFlowCanvas()
    const claim = '관측을 바탕으로 전환 시점을 정했다'
    const added = { fact_id: 'source-claim', seq: 1, recorded_at: '2026-12-02T05:00:00Z', claim_text: claim }
    const updated = [
      { ...added, seq: 10, recorded_at: '2026-12-02T09:30:00Z', claim_text: '정확한 수정 기록' },
      { ...added, seq: 9, recorded_at: '2026-12-02T08:30:00Z' },
      { ...added, seq: 8, recorded_at: '2026-12-01T09:30:00Z' },
      { ...added, seq: 7, recorded_at: '2026-11-30T09:30:00Z' },
      { ...added, seq: 6, recorded_at: '2026-11-29T09:30:00Z' },
      { ...added, seq: 66, recorded_at: undefined },
      { ...added, fact_id: 'same-name', seq: 99, recorded_at: '2026-12-02T09:30:00Z', claim_text: '정확한 수정 기록' },
    ]
    const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_796_200_000 }
    globalThis.fetch = vi.fn<typeof fetch>(async (input) => {
      const url = new URL(input instanceof Request ? input.url : input.toString(), window.location.origin)
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
          source: 'world_memory_db', ledger_state: 'available',
          claims: ['source-claim', 'same-name'].map((claim_id) => ({ claim_id, claim, category: 'fact', stage: 'canonical' })),
          edges: [], active_conflicts: [],
        } }))
      }
      if (url.pathname === '/api/v1/memory/diff') {
        return jsonResponse({ ...envelope, data: {
          range: { window: url.searchParams.get('window') }, added: [added], updated, retracted: [], history: { missing_evidence: 2 },
        } })
      }
      return jsonResponse({ error: 'unexpected memory request' }, 404)
    })
    await renderDive(container)
    const world = within(container)
    const chronology = () => within(world.getByRole('region', { name: '공유 기억 연대기' }))
    await vi.waitFor(() => expect(chronology().getByText(/최근 24시간/)).toBeDefined())
    pickPeriod('7d')
    await vi.waitFor(() => expect(chronology().getByText(/최근 7일/)).toBeDefined())
    const kind = chronology().getByRole('combobox', { name: '변경 유형' }) as HTMLSelectElement
    kind.value = 'added'
    kind.dispatchEvent(new Event('change', { bubbles: true }))
    const openMap = await vi.waitFor(() => chronology().getByRole('button', { name: /현재 기억을 지도에서 보기/ }))
    fireEvent.click(openMap)
    const strip = within(await world.findByRole('region', { name: '선택한 기억의 변경일' }))
    expect(strip.getByText(/최근 7일.*일부 기록/)).toBeDefined()
    expect(strip.getAllByRole('button').map((button) => button.querySelector('time')?.dateTime)).toEqual([
      '2026-12-02T09:30:00.000Z', '2026-12-01T09:30:00.000Z', '2026-11-30T09:30:00.000Z',
    ])
    fireEvent.click(strip.getByRole('button', { name: /리비전 10 연대기에서 보기/ }))
    const exact = within(await vi.waitFor(() => chronology().getByRole('region', { name: '선택한 변경' })))
    expect(exact.getByText('선택한 변경 · 현재 필터 밖')).toBeDefined()
    expect(exact.getByText('r10')).toBeDefined()
    expect(exact.queryByText('r99')).toBeNull()
    expect(kind.value).toBe('added')
    expect(chronology().getByText(/최근 7일/)).toBeDefined()
    expect(document.activeElement).toBe(world.getByRole('tab', { name: '연대기' }))

    kind.value = ''
    kind.dispatchEvent(new Event('change', { bubbles: true }))
    fireEvent.click(chronology().getByRole('button', { name: '3D 시간 단면' }))
    const slices = await chronology().findByRole('figure', { name: '3D 시간 단면' })
    const pin = () => slices.querySelector('.wt-slice-pin')?.getAttribute('data-slice-index')
    const active = () => slices.querySelector('.wt-slice-layer[data-active="true"]')?.getAttribute('data-slice-index')
    const owner = await vi.waitFor(() => {
      expect(pin()).toBeDefined()
      return pin()
    })
    const periods = within(within(slices).getByRole('group', { name: '단면 시간 구간' })).getAllByRole('button')
    const adjacent = owner === '0' ? 1 : Number(owner) - 1
    expect(active()).toBe(owner)
    fireEvent.click(periods[adjacent]!)
    await vi.waitFor(() => expect(active()).toBe(String(adjacent)))
    const map = world.getByRole('tab', { name: '관계도' })
    const timeline = world.getByRole('tab', { name: '연대기' })
    fireEvent.click(map)
    await world.findByRole('region', { name: '선택한 기억의 변경일' })
    fireEvent.click(timeline)
    expect(active()).toBe(String(adjacent))
    fireEvent.click(map)
    const reopened = within(await world.findByRole('region', { name: '선택한 기억의 변경일' }))
    fireEvent.click(reopened.getByRole('button', { name: /리비전 10 연대기에서 보기/ }))
    await vi.waitFor(() => expect(active()).toBe(owner))
    expect(pin()).toBe(owner)

    fireEvent.click(world.getByRole('button', { name: '선택한 기억 또는 변경 지우기' }))
    await vi.waitFor(() => expect(chronology().queryByRole('region', { name: '선택한 변경' })).toBeNull())
  })

  it('returns from the map to the same filtered chronology page', async () => {
    const facts = [
      { claim_id: 'wf-fact', claim: 'Observed fact', category: 'fact' },
      { claim_id: 'wf-rule', claim: 'Operating rule', category: 'constraint' },
    ]
    const now = 1_796_200_000
    const changes = [
      ...Array.from({ length: 14 }, (_, index) => ({
        seq: index + 1, fact_id: 'wf-fact', ts: now - index * 60, claim_text: `Observed change ${index + 1}`,
      })),
      { seq: 15, fact_id: 'wf-rule', ts: now, claim_text: 'Rule updated' },
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(input instanceof Request ? input.url : input.toString(), window.location.origin)
      const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: now }
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
          source: 'world_memory_db', ledger_state: 'available',
          inventory: { claims_count: facts.length, facts_count: facts.length },
          claims: facts.map((fact) => ({
            ...fact, stage: 'canonical', support_count: 1, supporting_keepers: [],
            has_source_bound: false, scope: 'workspace', revision: 1, facets: [],
          })),
          edges: [], active_conflicts: [],
        } }))
      }
      if (url.pathname === '/api/v1/memory/diff') {
        return jsonResponse({ ...envelope, data: {
          scope: { kind: 'world' }, range: { window: url.searchParams.get('window') },
          added: [], updated: changes, retracted: [],
        } })
      }
      return jsonResponse({ error: 'unexpected memory request' }, 404)
    }) as typeof fetch

    await renderDive(container)
    const view = within(container)
    const scope = within(await within(await view.findByTestId('world-mg-shell'))
      .findByRole('region', { name: '공유 기억 연대기' }))
    const category = await scope.findByRole<HTMLSelectElement>('combobox', { name: '현재 기억의 카테고리' })
    const readPage = (chronology: typeof scope) => within(chronology.getByRole('group', { name: '연대기 페이지' }))
      .getByRole('status').textContent
    category.value = 'fact'
    category.dispatchEvent(new Event('change', { bubbles: true }))
    await vi.waitFor(() => expect(readPage(scope)).toBe('1–12 / 14'))
    fireEvent.click(scope.getByRole('button', { name: '다음 기록 페이지' }))
    await vi.waitFor(() => expect(readPage(scope)).toBe('13–14 / 14'))

    const [openClaim] = scope.getAllByRole('button', { name: '현재 기억을 지도에서 보기' })
    fireEvent.click(openClaim!)
    await vi.waitFor(() => expect(view.getByTestId('mg-inspector').textContent).toContain('Observed fact'))
    expect(view.queryByRole('region', { name: '공유 기억 연대기' })).toBeNull()
    expect(view.queryByRole('combobox', { name: '현재 기억의 카테고리' })).toBeNull()

    fireEvent.click(view.getByRole('tab', { name: '연대기' }))
    const reopened = within(await view.findByRole('region', { name: '공유 기억 연대기' }))
    expect(reopened.getByRole('combobox', { name: '현재 기억의 카테고리' })).toHaveProperty('value', 'fact')
    expect(readPage(reopened)).toBe('13–14 / 14')

    bumpSessionEpoch()
    await openDive(container)
    await vi.waitFor(() => {
      const next = within(within(view.getByTestId('world-mg-shell'))
        .getByRole('region', { name: '공유 기억 연대기' }))
      expect(next.getByRole('combobox', { name: '현재 기억의 카테고리' })).toHaveProperty('value', '')
      expect(readPage(next)).toBe('1–12 / 15')
    })
  })

  it('opens the private roster lazily and refreshes the selected record before reading the reverse direction', async () => {
    stubWorldFlowCanvas()
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-member' })
    let settled = false
    const { roster, requests } = stubDirectPicker([], () => ['own-birch', 'own-cedar'], () =>
      settled ? { state: 'Succeeded', settled_at: 1_796_200_020 } : { state: 'Running', settled_at: null })

    await renderDive(container)
    const comparison = await openKeeperComparison(container)
    expect(roster).not.toHaveBeenCalled()
    fireEvent.click(await comparison.findByRole('button', { name: '직접 요청' }))
    const privateView = within(await comparison.findByRole('region', { name: PRIVATE_COMPARE }))
    await vi.waitFor(() => expect(keeperOptionValues(privateView)).toEqual(['own-birch', 'own-cedar']))
    expect(roster).toHaveBeenCalledTimes(1)
    expect(requests).not.toHaveBeenCalled()
    chooseComparisonKeeper(privateView, '첫 번째 Keeper', 'own-birch')
    await vi.waitFor(() => expect((privateView.getByRole('combobox', { name: '두 번째 Keeper' }) as HTMLSelectElement)
      .querySelector('option[value="own-birch"]')).toHaveProperty('disabled', true))
    chooseComparisonKeeper(privateView, '두 번째 Keeper', 'own-cedar')
    const history = await privateView.findByRole('list', { name: '직접 요청 기록' })
    const record = history.querySelector('details')!
    const summary = record.querySelector('summary')!
    summary.focus()
    fireEvent.click(summary)
    expect(record.open).toBe(true)
    expect(record.querySelector('code')?.textContent).toBe('from-own-birch-to-own-cedar')
    expect(requests).toHaveBeenCalledExactlyOnceWith('own-cedar', 'own-birch')

    settled = true
    rereadMountedViews()
    await privateView.findByText('완료')
    expect(roster).toHaveBeenCalledTimes(2)
    expect(requests.mock.calls).toEqual([['own-cedar', 'own-birch'], ['own-cedar', 'own-birch']])
    expect(record.isConnected && record.open).toBe(true)
    expect(record.querySelectorAll('time')[2]?.dateTime).toBe(new Date(1_796_200_020_000).toISOString())
    expect(document.activeElement).toBe(summary)

    fireEvent.click(privateView.getByRole('button', { name: 'own-cedar에서 own-birch(으)로 보낸 요청' }))
    await vi.waitFor(() => expect(requests.mock.calls).toEqual([
      ['own-cedar', 'own-birch'], ['own-cedar', 'own-birch'], ['own-birch', 'own-cedar'],
    ]))
  })

  it('seeds only authorized public choices and leaves public comparison independent of the private picker', async () => {
    stubWorldFlowCanvas()
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin' })
    const { roster, requests } = stubDirectPicker(['own-first', 'public-other'], () => ['operator-other', 'own-first'])

    await renderDive(container)
    const comparison = await openKeeperComparison(container)
    chooseComparisonKeeper(comparison, '첫 번째 Keeper', 'own-first')
    chooseComparisonKeeper(comparison, '두 번째 Keeper', 'public-other')
    expect(roster).not.toHaveBeenCalled()
    fireEvent.click(await comparison.findByRole('button', { name: '직접 요청' }))
    const privateView = within(await comparison.findByRole('region', { name: PRIVATE_COMPARE }))
    await vi.waitFor(() => expect(keeperOptionValues(privateView).sort()).toEqual(['operator-other', 'own-first']))
    expect(privateView.getByRole('combobox', { name: '첫 번째 Keeper' })).toHaveProperty('value', 'own-first')
    expect(privateView.getByRole('combobox', { name: '두 번째 Keeper' })).toHaveProperty('value', '')
    expect(requests).not.toHaveBeenCalled()
    chooseComparisonKeeper(privateView, '두 번째 Keeper', 'operator-other')
    await privateView.findByRole('list', { name: '직접 요청 기록' })
    expect(requests).toHaveBeenCalledExactlyOnceWith('operator-other', 'own-first')
    fireEvent.click(comparison.getByRole('button', { name: /기억 관계/ }))
    await vi.waitFor(() => expect(comparison.queryByRole('region', { name: PRIVATE_COMPARE })).toBeNull())
    expect(comparison.getByRole('combobox', { name: '두 번째 Keeper' })).toHaveProperty('value', 'public-other')
  })

  it('offers no private reads in a shared session even after opening the request view', async () => {
    stubWorldFlowCanvas()
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    const { roster, requests } = stubDirectPicker(['public-first', 'public-second'], () => ['private-unexpected'])
    await renderDive(container)
    const comparison = await openKeeperComparison(container)
    fireEvent.click(await comparison.findByRole('button', { name: '직접 요청' }))
    const direct = within(await comparison.findByRole('region', { name: PRIVATE_COMPARE }))
    await direct.findByText(/공유 조회 세션/)
    expect(direct.queryByRole('combobox')).toBeNull()
    expect(roster).not.toHaveBeenCalled()
    expect(requests).not.toHaveBeenCalled()
  })

  it('discards a pending private roster and selection at a session epoch change', async () => {
    stubWorldFlowCanvas()
    let release!: (names: readonly string[]) => void
    const previous = new Promise<readonly string[]>((resolve) => { release = resolve })
    let active = previous
    const { roster, requests } = stubDirectPicker([], () => active)
    await renderDive(container)
    const comparison = await openKeeperComparison(container)
    fireEvent.click(await comparison.findByRole('button', { name: '직접 요청' }))
    await vi.waitFor(() => expect(roster).toHaveBeenCalledTimes(1))
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-replacement' })
    active = Promise.resolve(['replacement-birch', 'replacement-elm'])
    bumpSessionEpoch()
    await openDive(container)
    const view = within(container)
    await vi.waitFor(() => expect(view.queryByRole('region', { name: PRIVATE_COMPARE })).toBeNull())
    const reopened = await openKeeperComparison(container)
    fireEvent.click(await reopened.findByRole('button', { name: '직접 요청' }))
    const next = within(await reopened.findByRole('region', { name: PRIVATE_COMPARE }))
    await vi.waitFor(() => expect(keeperOptionValues(next).sort()).toEqual(['replacement-birch', 'replacement-elm']))
    release(['former-owner'])
    await previous
    expect(next.queryByRole('option', { name: 'former-owner' })).toBeNull()
    expect(next.getByRole('combobox', { name: '첫 번째 Keeper' })).toHaveProperty('value', '')
    expect(requests).not.toHaveBeenCalled()
  })

  it('keeps the dated replacement selected while switching map endpoints and returning to its record', async () => {
    stubWorldFlowCanvas()
    const now = 1_796_200_000
    const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: now }
    const recordedAt = '2026-12-02T03:04:05Z'
    let priorIsPublic = true
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(input instanceof Request ? input.url : input.toString(), window.location.origin)
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
          source: 'world_memory_db', ledger_state: 'available',
          claims: [
            { claim_id: 'wf-after', claim: 'Verified finding' },
            ...(priorIsPublic ? [{ claim_id: 'wf-before', claim: 'Original assumption' }] : []),
          ].map((claim) => ({ ...claim, category: 'fact', stage: 'canonical' })),
          edges: priorIsPublic ? [{ from_fact_id: 'wf-after', to_fact_id: 'wf-before', kind: 'supersedes', created_seq: 48 }] : [],
          active_conflicts: [],
        } }))
      }
      if (url.pathname === '/api/v1/memory/diff') {
        return jsonResponse({ ...envelope, data: {
          range: { window: url.searchParams.get('window') },
          revisions: [{ rev: 48, fact_id: 'wf-after', op: 'edge_added', recorded_at: recordedAt }],
        } })
      }
      return jsonResponse({ error: 'unexpected memory request' }, 404)
    })
    globalThis.fetch = fetchMock
    await renderDive(container)
    const world = within(container)
    fireEvent.click(await world.findByRole('button', { name: '현재 기억을 지도에서 보기' }))
    const route = await world.findByRole('region', { name: '선택한 대체 관계' })
    const prior = within(route).getByRole('button', { name: '이전 기억 Original assumption' })
    const successor = within(route).getByRole('button', { name: '대체한 기억 Verified finding' })
    await vi.waitFor(() => expect(document.activeElement).toBe(route))
    expect(route.querySelector('time')?.dateTime).toBe('2026-12-02T03:04:05.000Z')
    expect(successor.getAttribute('aria-pressed')).toBe('true')
    prior.focus()
    fireEvent.click(prior)
    await vi.waitFor(() => expect(prior.getAttribute('aria-pressed')).toBe('true'))
    expect(document.activeElement).toBe(prior)
    expect(within(route).getByLabelText('리비전 48')).toBeDefined()
    fireEvent.click(within(route).getByRole('button', { name: '연대기에서 기록 보기' }))
    const record = await world.findByRole('region', { name: '선택한 관계 기록' })
    expect(record.querySelector('time')?.dateTime).toBe(route.querySelector('time')?.dateTime)
    expect(within(record).getByLabelText('리비전 48')).toBeDefined()
    expect(document.activeElement).toBe(record)
    expect(fetchMock.mock.calls.some(([input]) => String(input).includes('from_rev='))).toBe(false)

    fireEvent.click(within(record).getByRole('button', { name: '현재 기억을 지도에서 보기' }))
    const reopened = await world.findByRole('region', { name: '선택한 대체 관계' })
    await vi.waitFor(() => expect(document.activeElement).toBe(reopened))
    priorIsPublic = false
    rereadMountedViews()
    await vi.waitFor(() => {
      expect(world.queryByRole('region', { name: '선택한 대체 관계' })).toBeNull()
      expect(document.activeElement).toBe(world.getByRole('tab', { name: '관계도' }))
    })
  })

  it('opens a retired public memory from a reply link and hides its replacement while the reads disagree', async () => {
    stubWorldFlowCanvas()
    resetRouterForTests('/knowledge/memory?claim=wf-before&claim_revision=1&claim_seq=12')
    const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_796_200_000 }
    let worldRev = 49
    let includeReplacement = true
    const request = vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
        source: 'world_memory_db', ledger_state: 'available',
        claims: [{ claim_id: 'wf-after', claim: 'Independently verified finding', category: 'fact', stage: 'canonical' }],
        recent_batches: { status: 'available', last_committed_seq: worldRev },
        edges: [],
      } }))
      if (url.pathname === '/api/v1/memory/diff') return jsonResponse({ ...envelope, data: {
        source: 'world_memory_db', observed_rev: includeReplacement ? 49 : worldRev,
        range: { window: url.searchParams.get('window') },
        revisions: [{ rev: 48, fact_id: 'wf-after', op: 'edge_added', recorded_at: '2026-12-02T03:04:05Z',
          ...(includeReplacement && { replacement: {
            predecessor: { fact_id: 'wf-before', claim: 'Original public assumption' },
            successor: { fact_id: 'wf-after', claim: 'Independently verified finding' },
          } }),
        }],
      } })
      return jsonResponse({ error: 'unexpected memory request' }, 404)
    })
    globalThis.fetch = request
    render(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    fireEvent.click(await view.findByRole('button', { name: '최근 대체 관계 보기' }))
    const record = await view.findByRole('region', { name: '선택한 관계 기록' })
    expect(record.querySelector('time')?.dateTime).toBe('2026-12-02T03:04:05.000Z')
    expect(document.activeElement).toBe(record)
    expect(within(record).getByText('Original public assumption')).toBeDefined()
    expect(within(record).getByText('대체한 기억 · 조회 시점 문장')).toBeDefined()

    fireEvent.click(within(record).getByRole('button', { name: '현재 기억을 지도에서 보기' }))
    const route = await view.findByRole('region', { name: '선택한 대체 관계' })
    expect(within(route).getByText('Original public assumption')).toBeDefined()
    const successorInspector = within(view.getByTestId('mg-inspector'))
    expect(successorInspector.queryByRole('button', { name: '답변에 쓰인 기억 보기' })).toBeNull()
    expect(successorInspector.getByRole('button', { name: '답변의 원래 기억 보기' })).toBeDefined()
    expect(within(route).queryByRole('button', { name: /이전 기억/ })).toBeNull()
    expect(within(route).getByRole('button', { name: /대체한 기억.*Independently verified finding/ })
      .getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(within(route).getByRole('button', { name: '연대기에서 기록 보기' }))
    expect(document.activeElement).toBe(await view.findByRole('region', { name: '선택한 관계 기록' }))
    expect(request.mock.calls.some(([url]) => String(url).includes('from_rev='))).toBe(false)

    worldRev += 1
    rereadMountedViews()
    await vi.waitFor(() => expect(view.queryByText('Original public assumption')).toBeNull())
    expect(view.queryByRole('button', { name: '최근 대체 관계 보기' })).toBeNull()
    includeReplacement = false
    rereadMountedViews()
    await vi.waitFor(() => {
      expect(resourceCache.observe('kn:memory:diff:24h').value).toMatchObject({ stale: false, data: { observedRev: worldRev } })
      expect(view.queryByText('Original public assumption')).toBeNull()
    })
  })

  it('recovers a selected relation from dated history and follows current public visibility during refresh', async () => {
    stubWorldFlowCanvas()
    const claims = [
      { claim_id: 'wf-result', claim: 'Current result of the relation', keeper: 'atlas' },
      { claim_id: 'wf-source', claim: 'Recorded public source', keeper: 'beta' },
    ].map(({ keeper, ...claim }) => ({
      ...claim, category: 'fact', stage: 'canonical', supporting_keepers: [keeper],
    }))
    const revision = { rev: 12, fact_id: 'wf-result', op: 'edge_added', recorded_at: '2026-11-28T04:00:00Z' }
    const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_796_200_000 }
    let resultIsPublic = true
    let releasePeriod: () => void = () => {}
    const periodRefresh = new Promise<void>((resolve) => { releasePeriod = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(input instanceof Request ? input.url : input.toString(), window.location.origin)
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({ ...envelope, data: {
          source: 'world_memory_db', ledger_state: 'available',
          claims: resultIsPublic ? claims : [claims[1]],
          edges: resultIsPublic ? [{
            from_fact_id: 'wf-result', to_fact_id: 'wf-source', kind: 'refines', created_seq: 12,
            reason: 'Explains relation evidence',
          }] : [],
          active_conflicts: [],
        } }))
      }
      if (url.pathname === '/api/v1/memory/diff') {
        const win = url.searchParams.get('window')
        if (url.searchParams.has('from_rev')) {
          return jsonResponse({ ...envelope, data: { range: { window: null, from_rev: 12, to_rev: 12 }, revisions: [] } })
        }
        if (!resultIsPublic) await periodRefresh
        return jsonResponse({ ...envelope, data: {
          range: { window: win, from_unix: Date.parse(win === '7d' ? '2026-11-26T08:00:00Z' : '2026-12-02T08:00:00Z') / 1_000 },
          revisions: win === '7d' && resultIsPublic ? [revision] : [],
        } })
      }
      return jsonResponse({})
    }) as typeof fetch

    try {
      await renderDive(container)
      const view = within(container)
      fireEvent.click(await view.findByRole('tab', { name: '관계도' }))
      fireEvent.click(await view.findByRole('button', { name: '두 Keeper 비교' }))
      const comparison = within(await view.findByRole('region', { name: '두 Keeper 비교' }))
      const chooseKeeper = (name: string, id: string) => {
        const select = comparison.getByRole<HTMLSelectElement>('combobox', { name })
        select.value = id
        select.dispatchEvent(new Event('change', { bubbles: true }))
      }
      chooseKeeper('첫 번째 Keeper', 'atlas')
      chooseKeeper('두 번째 Keeper', 'beta')
      fireEvent.click(await comparison.findByRole('button', { name: /기억 관계/ }))
      fireEvent.click(await comparison.findByRole('button', { name: /Recorded public source/ }))
      await vi.waitFor(() => expect(view.getByTestId('mg-inspector').textContent).toContain('Recorded public source'))
      fireEvent.click(await comparison.findByRole('button', { name: '관계 기록 r12 보기' }))

      let history = within(await view.findByRole('region', { name: '공유 기억 연대기' }))
      const unavailable = '관계 기록 r12의 날짜를 확인할 수 없습니다.'
      await history.findByText(unavailable)
      pickPeriod('7d')
      const selected = await history.findByRole('region', { name: '선택한 관계 기록' })
      expect(selected.querySelector('time')?.getAttribute('datetime')).toBe('2026-11-28T04:00:00.000Z')
      expect(selected.textContent).toContain('Explains relation evidence')
      expect(history.queryByText(unavailable)).toBeNull()

      pickPeriod('24h')
      await history.findByRole('heading', { name: '선택한 관계 기록 · 조회 기간 밖' })
      expect(selected.querySelector('time')?.getAttribute('datetime')).toBe('2026-11-28T04:00:00.000Z')
      pickPeriod('7d')
      await history.findByRole('region', { name: '선택한 관계 기록' })
      await vi.waitFor(() => expect(history.getAllByLabelText('리비전 12')).toHaveLength(2))

      const selectedRevision = within(history.getByRole('region', { name: '선택한 관계 기록' }))
      fireEvent.click(selectedRevision.getByRole('button', { name: '현재 기억을 지도에서 보기' }))
      const inspector = await view.findByTestId('mg-inspector')
      expect(inspector.querySelector('.mg-inspector-claim')?.textContent).toBe('Current result of the relation')
      expect(view.getByRole('tab', { name: '관계도' }).getAttribute('aria-selected')).toBe('true')
      expect(view.getByRole('group', { name: '현재 선택' }).querySelector('time')?.dateTime).toBe('2026-11-28T04:00:00.000Z')
      fireEvent.click(view.getByRole('tab', { name: '연대기' }))
      history = within(await view.findByRole('region', { name: '공유 기억 연대기' }))

      resultIsPublic = false
      rereadMountedViews()
      await vi.waitFor(() => {
        const pinned = history.getByRole('region', { name: '선택한 관계 기록' })
        expect(pinned.textContent).not.toContain('Explains relation evidence')
        expect(view.getByRole('region', { name: '공유 기억 연대기' }).textContent).not.toContain('wf-result')
        expect(pinned.querySelector('time')?.getAttribute('datetime')).toBe('2026-11-28T04:00:00.000Z')
        expect(within(pinned).queryByRole('button', { name: '현재 기억을 지도에서 보기' })).toBeNull()
        expect(view.getByRole('group', { name: '현재 선택' }).textContent).not.toContain('wf-result')
        expect(history.getAllByLabelText('리비전 12')).toHaveLength(2)
      })

      fireEvent.click(history.getByRole('button', { name: 'Keeper 시간 레인' }))
      const lanes = await history.findByRole('figure', { name: 'Keeper별 시간 레인' })
      expect(lanes.textContent).not.toContain('wf-result')
      expect(within(lanes).getByRole('button', { name: /관계 추가$/, pressed: true })).toBeTruthy()

      fireEvent.click(history.getByRole('button', { name: '3D 시간 단면' }))
      const slices = await history.findByRole('figure', { name: '3D 시간 단면' })
      expect(slices.textContent).not.toContain('wf-result')
      expect(slices.querySelector('[title*="wf-result"], [aria-label*="wf-result"]')).toBeNull()

      releasePeriod()
      fireEvent.click(history.getByRole('button', { name: '변경 목록' }))
      await vi.waitFor(() => expect(history.getAllByLabelText('리비전 12')).toHaveLength(1))
    } finally {
      releasePeriod()
    }
  })

  it('renders World relation/conflict graph from additive edges and structured Before/After diff cards', async () => {
    const exactReads: string[] = []
    let sourceIsPublic = true
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input.toString()
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_794_700_000,
          data: {
            source: 'world_memory_db',
            ledger_state: 'available',
            inventory: { ledger_sha256: 'mvcc-sha-1', claims_count: 2, facts_count: 2, conflicts_count: 0, excluded_count: 0 },
            world_mvcc: { digest_revision: 8, digest_sha256: 'dig-1', edges_count: 1, index_count: 0, canonical_count: 1, wiki_count: 0, artifact_count: 0, resource_count: 0 },
            claims: [
              {
                claim_id: 'wf-1',
                claim: 'Use strict OKLCH tokens across Dashboard CSS',
                stage: 'canonical',
                supporting_keepers: ['atlas'],
                support_count: 1,
                has_source_bound: true,
                category: 'constraint',
                scope: 'workspace',
                facets: ['css'],
                revision: 3,
              },
              {
                claim_id: 'wf-2',
                claim: 'Synthesized multi-node memory visualization contract',
                stage: 'consolidated',
                supporting_keepers: ['atlas', 'ocaml-dev'],
                support_count: 2,
                has_source_bound: false,
                category: 'validated_approach',
                scope: 'workspace',
                facets: ['graph'],
                revision: 4,
              },
            ].filter(({ claim_id }) => sourceIsPublic || claim_id !== 'wf-1'),
            edges: sourceIsPublic ? [
              {
                from_fact_id: 'wf-2',
                to_fact_id: 'wf-1',
                kind: 'refines',
                reason: 'Derived UI spec from OKLCH policy',
                created_seq: 12,
              },
            ] : [],
            active_conflicts: [],
            briefing: { status: 'current', text: 'World synced', source_ids_count: 2 },
            recent_batches: { status: 'available', error: null, last_committed_seq: 17, committed_changes_count: 1, incomplete_batches_count: 0, aborted_batches_count: 0, recent_changes: [] },
            librarian_writers: { writers: 'running', error: 0, warn: 0, keepers: [] },
          },
        }))
      }
      if (url.includes('/api/v1/memory/diff')) {
        const params = new URL(url, window.location.origin).searchParams
        if (params.has('from_rev')) {
          exactReads.push(params.toString())
          return jsonResponse({
            schema_version: 1,
            instance_id: 'inst-1',
            generated_at_unix: 1_794_700_000,
            data: {
              scope: { kind: 'world' },
              range: { window: null, from_rev: 12, to_rev: 12 },
              revisions: [{ rev: 12, fact_id: 'wf-2', op: 'edge_added', recorded_at: '2026-11-01T14:12:36Z' }],
            },
          })
        }
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_794_700_000,
          data: {
            scope: { kind: 'world' },
            range: { window: '24h', from_rev: 1, to_rev: 8, from_unix: null, to_unix: null },
            counts: { total_claims_now: 2, added: 1, updated: 1, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
            retrieval_heat: { status: 'complete', hot: 1, warm: 1, cold: 0, never_retrieved: 0, total_events: 2, unreadable_event_lines: 0 },
            revisions: [],
            added: [{
              seq: 16, fact_id: 'wf-2', author_keeper: 'ocaml-dev',
              recorded_at: '2026-12-01T07:00:00Z',
              claim_text: 'Synthesized multi-node memory visualization contract',
            }],
            updated: [
              {
                seq: 17,
                fact_id: 'wf-1',
                before_text: 'Raw hex permitted',
                claim_text: 'Use strict OKLCH tokens across Dashboard CSS',
                author_keeper: 'atlas',
                recorded_at: '2026-12-01T08:00:00Z',
                summary: 'Hardened OKLCH SSOT constraint',
              },
            ],
            retracted: [],
            unparseable_timestamps: 0,
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    await renderDive(container)

    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-tab-chronology"]')?.getAttribute('aria-selected')).toBe('true')
      expect(container.querySelector('[data-testid="world-memory-chronology"]')?.textContent).toContain('Use strict OKLCH tokens')
    })
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-browse"]')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="world-memory-categories"]')?.textContent).toContain('Use strict OKLCH tokens')
    })
    const openConstraint = container.querySelector<HTMLButtonElement>(
      '[data-testid="world-memory-categories"] button[aria-label*="Use strict OKLCH tokens"]',
    )!
    openConstraint.click()
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[data-testid="mg-node"]')).toHaveLength(2)
      expect(container.querySelectorAll('[data-testid="mg-edge"]')).toHaveLength(1)
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('wf-1')
    })

    // Switching views keeps the selected claim, while selecting the end of a relation changes it.
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-matrix"]')!.click()
    const matrix = () => container.querySelector('[data-testid="world-memory-relation-matrix"]')
    await vi.waitFor(() => expect(matrix()?.querySelector('.wm-matrix-tally:not(.is-empty)')).not.toBeNull())
    matrix()?.querySelector<HTMLButtonElement>('.wm-matrix-tally:not(.is-empty)')?.click()
    await vi.waitFor(() => {
      expect(matrix()?.querySelector('[aria-label^="출처 기억"]')?.getAttribute('aria-pressed')).toBe('true')
    })
    matrix()?.querySelector<HTMLButtonElement>('[aria-label^="결과 기억"]')?.click()
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('wf-2')
    })
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-chronology"]')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('.wc-entry[aria-current="true"]')?.textContent).toContain('Synthesized multi-node')
    })

    // Switch to Temporal Diff -> Updated and verify structured Before/After card
    const diffTab = [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')]
      .find((b) => b.textContent?.includes('바뀐 기억'))!
    diffTab.click()
    await vi.waitFor(() => expect(container.querySelector('[aria-label="시간별 기억 변화"]')).not.toBeNull())

    const updatedBtn = [...container.querySelectorAll<HTMLButtonElement>('[aria-label="변경 유형"] button')]
      .find((b) => b.textContent?.includes('수정'))!
    updatedBtn.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="memory-diff-entry"]')).not.toBeNull())

    const entry = container.querySelector('[data-testid="memory-diff-entry"]')!
    expect(entry.textContent).toContain('Raw hex permitted')
    expect(entry.textContent).toContain('Use strict OKLCH tokens across Dashboard CSS')
    expect(entry.textContent).toContain('변경 전')
    expect(entry.textContent).toContain('변경 후')

    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('wf-2')
    })
    const openComparison = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '두 Keeper 비교')!
    openComparison.click()
    const comparison = () => container.querySelector('section[aria-label="두 Keeper 비교"]')
    await vi.waitFor(() => expect(comparison()).not.toBeNull())
    const choose = (index: number, value: string) => {
      const select = comparison()!.querySelectorAll<HTMLSelectElement>('select')[index]!
      select.value = value
      select.dispatchEvent(new Event('change', { bubbles: true }))
    }
    choose(0, 'atlas')
    choose(1, 'ocaml-dev')
    await vi.waitFor(() => {
      const shared = comparison()!.querySelector('[aria-label="두 Keeper가 함께 기여한 기억"]')
      expect(shared?.textContent).toContain('Synthesized multi-node memory visualization contract')
      expect(shared?.textContent).toContain('atlas')
      expect(shared?.textContent).toContain('ocaml-dev')
    })
    const relations = [...comparison()!.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.includes('기억 관계'))!
    relations.click()
    await vi.waitFor(() => {
      expect(comparison()!.querySelector('[aria-label="출처에서 결과로 구체화"]')).not.toBeNull()
      expect(comparison()!.querySelector('.wk-comparison-reason')?.textContent).toContain('Derived UI spec from OKLCH policy')
    })
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-chronology"]')!.click()
    await vi.waitFor(() => expect(comparison()).toBeNull())
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!.click()
    await vi.waitFor(() => {
      const keepers = Array.from(comparison()?.querySelectorAll('select') ?? [], (select) => select.value)
      expect(keepers).toEqual(['atlas', 'ocaml-dev'])
      expect(comparison()?.querySelector('.wk-comparison-reason')?.textContent).toContain('Derived UI spec from OKLCH policy')
    })
    const endpoints = comparison()!.querySelectorAll<HTMLButtonElement>('.wk-comparison-claim')
    expect(endpoints[0]?.textContent).toContain('Use strict OKLCH tokens')
    expect(endpoints[1]?.textContent).toContain('Synthesized multi-node')
    endpoints[0]!.click()
    await vi.waitFor(() => {
      const inspector = container.querySelector('[data-testid="mg-inspector"]')
      expect(inspector?.textContent).toContain('wf-1')
      expect(document.activeElement).toBe(inspector?.querySelector('.mg-inspector-claim'))
      expect(endpoints[0]?.getAttribute('aria-current')).toBe('true')
      expect(endpoints[1]?.getAttribute('aria-current')).toBeNull()
    })

    const revisionLink = [...comparison()!.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.includes('관계 기록 r12 보기'))!
    revisionLink.click()
    await vi.waitFor(() => {
      const record = container.querySelector('[aria-label="선택한 관계 기록"]')
      expect(record?.querySelector('time')?.getAttribute('datetime')).toBe('2026-11-01T14:12:36.000Z')
      expect(record?.textContent).toContain('Derived UI spec from OKLCH policy')
      expect(record?.textContent).toContain('Synthesized multi-node memory visualization contract')
      expect(record?.textContent).toContain('Use strict OKLCH tokens across Dashboard CSS')
    })
    expect(exactReads).toEqual(['scope=world&from_rev=12&to_rev=12'])
    expect(container.querySelector('[data-testid="mg-tab-chronology"]')?.getAttribute('aria-selected')).toBe('true')
    expect(document.activeElement).toBe(container.querySelector('[data-testid="mg-tab-chronology"]'))
    expect(timeWindow.peek()).toBe('24h')

    sourceIsPublic = false
    rereadMountedViews()
    await vi.waitFor(() => {
      const record = container.querySelector('[aria-label="선택한 관계 기록"]')
      expect(record?.querySelector('time')?.getAttribute('datetime')).toBe('2026-11-01T14:12:36.000Z')
      expect(record?.textContent).not.toContain('Use strict OKLCH tokens across Dashboard CSS')
      expect(record?.textContent).not.toContain('Derived UI spec from OKLCH policy')
      expect(record?.querySelector('button')?.textContent).toContain('현재 기억을 지도에서 보기')
    })
  })

  it('combines public World Memory scopes while retaining related claims', async () => {
    vi.spyOn(Element.prototype, 'clientWidth', 'get').mockReturnValue(1280)
    vi.spyOn(Element.prototype, 'clientHeight', 'get').mockReturnValue(650)
    const claims = [
      {
        claim_id: 'wf-shared', claim: 'Shared integration', category: 'validated_approach',
        supporting_keepers: ['atlas', 'beta'], facets: ['architecture'],
        provenance: {
          kind: 'proposed_by_keepers',
          proposals: [
            { keeper_id: 'atlas', source_fact_ids: [] },
            { keeper_id: 'beta', source_fact_ids: [] },
          ],
        },
      },
      {
        claim_id: 'wf-source', claim: 'Public foundation', category: 'world_state',
        supporting_keepers: ['atlas'], facets: ['architecture'],
        provenance: { kind: 'proposed_by', keeper_id: 'atlas', source_fact_ids: [] },
      },
      { claim_id: 'wf-atlas', claim: 'Atlas-only claim', category: 'constraint', supporting_keepers: ['atlas'], facets: ['policy'] },
      { claim_id: 'wf-beta', claim: 'Beta-only claim', category: 'fact', supporting_keepers: ['beta'], facets: [] },
      { claim_id: 'wf-unrelated', claim: 'Unrelated claim', category: 'lesson_learned', supporting_keepers: ['gamma'], facets: [] },
    ].map((claim) => ({
      ...claim,
      stage: 'canonical',
      scope: 'workspace',
      revision: 1,
      support_count: claim.supporting_keepers.length,
      has_source_bound: false,
    }))
    let snapshotClaims = claims
    const requestedPaths = new Set<string>()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(input instanceof Request ? input.url : input.toString(), window.location.origin)
      const diffScope = url.searchParams.get('scope')
      requestedPaths.add(
        isWorldMemoryGraphql(input)
          ? '/graphql?operationName=MemoryTabWorldMemoryQuery'
          : url.pathname === '/api/v1/memory/diff'
            ? `${url.pathname}?scope=${diffScope}`
            : url.pathname,
      )
      const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_794_700_000 }
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({
          ...envelope,
          data: {
            source: 'world_memory_db', ledger_state: 'available', claims: snapshotClaims,
            inventory: { claims_count: snapshotClaims.length, facts_count: snapshotClaims.length },
            edges: [{ from_fact_id: 'wf-shared', to_fact_id: 'wf-source', kind: 'refines' }],
            active_conflicts: [],
          },
        }))
      }
      if (url.pathname === '/api/v1/memory/diff' && diffScope === 'world') {
        return jsonResponse({ ...envelope, data: { scope: { kind: 'world' } } })
      }
      return jsonResponse({ error: 'unexpected memory request' }, 404)
    }) as typeof fetch

    const scopeControl = (id: string) => container.querySelector<HTMLElement>(`[data-testid="world-scope-${id}"]`)
    const selectScope = async (panel: string, label: string) => {
      const labelKey = (value: string) => value.toLowerCase().replace(/[\s_-]/g, '')
      const findChoice = () => [...(scopeControl(`${panel}-choices`)?.querySelectorAll<HTMLButtonElement>('button[aria-pressed]') ?? [])]
        .find((button) => labelKey(button.textContent ?? '').includes(labelKey(label)))
      await vi.waitFor(() => expect(findChoice()).toBeDefined())
      findChoice()!.click()
      await vi.waitFor(() => expect(findChoice()?.getAttribute('aria-pressed')).toBe('true'))
    }
    const graphNodes = () => [...container.querySelectorAll('[data-testid="world-mg-shell"] [data-testid="mg-node"]')]
    const checkGraph = (titles: readonly string[]) => {
      const labels = graphNodes().map((node) => node.getAttribute('aria-label') ?? '')
      expect(labels).toHaveLength(titles.length)
      for (const title of titles) expect(labels.some((label) => label.includes(title))).toBe(true)
    }
    const matchCounts = () => scopeControl('match-count')?.textContent?.match(/\d+/g)

    await renderDive(container)

    await vi.waitFor(() => expect(container.querySelector('[data-testid="mg-tab-categories"]')).not.toBeNull())
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!.click()
    await vi.waitFor(() => expect(scopeControl('keepers')).not.toBeNull())
    scopeControl('keepers')!.click()
    await selectScope('keepers', 'atlas')
    await selectScope('keepers', 'beta')
    await vi.waitFor(() => checkGraph(['Shared integration', 'Public foundation', 'Atlas-only claim', 'Beta-only claim']))
    scopeControl('common')!.click()
    await vi.waitFor(() => {
      checkGraph(['Shared integration', 'Public foundation'])
      expect(matchCounts()).toEqual(['1', '1'])
      expect(container.querySelectorAll('[data-testid="world-mg-shell"] [data-testid="mg-edge"]')).toHaveLength(1)
    })

    scopeControl('reset')!.click()
    scopeControl('categories')!.click()
    await selectScope('categories', 'constraint')
    await selectScope('categories', 'validated approach')
    await vi.waitFor(() => {
      checkGraph(['Shared integration', 'Public foundation', 'Atlas-only claim'])
      expect(matchCounts()).toEqual(['2', '1'])
    })

    scopeControl('reset')!.click()
    scopeControl('bundles')!.click()
    await selectScope('bundles', 'Public foundation')
    await selectScope('bundles', 'Atlas-only claim')
    await vi.waitFor(() => {
      checkGraph(['Shared integration', 'Public foundation', 'Atlas-only claim'])
      expect(matchCounts()).toEqual(['3', '0'])
    })

    const sharedNode = graphNodes().find((node) => node.getAttribute('aria-label')?.includes('Shared integration'))!
    sharedNode.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await vi.waitFor(() => expect(scopeControl('pin')).not.toBeNull())
    scopeControl('pin')!.click()
    await vi.waitFor(() => expect(scopeControl('pins')).not.toBeNull())
    scopeControl('pins')!.click()
    await vi.waitFor(() => {
      checkGraph(['Shared integration', 'Public foundation'])
      expect(matchCounts()).toEqual(['1', '1'])
    })

    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-tree"]')!.click()
    const treeRows = () => [...container.querySelectorAll('[data-testid="mg-tree-pane"] .mg-tree-item')]
    const treeRow = (claim: string) => treeRows().find((node) => node.querySelector('p')?.textContent === claim)
    await vi.waitFor(() => {
      expect(treeRows()).toHaveLength(2)
      expect(treeRow('Shared integration')?.textContent).toContain('직접 일치')
      expect(treeRow('Public foundation')?.textContent).toContain('연결된 기억')
    })

    scopeControl('reset')!.click()
    await selectScope('bundles', 'Atlas-only claim')
    await vi.waitFor(() => {
      expect(treeRows()).toHaveLength(1)
      expect(treeRow('Atlas-only claim')).toBeDefined()
    })
    snapshotClaims = claims.filter((claim) => claim.claim_id !== 'wf-atlas')
    rereadMountedViews()
    await vi.waitFor(() => {
      expect(scopeControl('match-count')).toBeNull()
      expect(treeRows()).toHaveLength(snapshotClaims.length)
      expect(treeRow('Atlas-only claim')).toBeUndefined()
      expect(treeRow('Unrelated claim')).toBeDefined()
    })
    expect([...requestedPaths].sort()).toEqual([
      '/api/v1/dashboard/workspace-memory-curator',
      '/api/v1/memory/diff?scope=world',
      '/graphql?operationName=MemoryTabWorldMemoryQuery',
    ])
  })

  it.each([null, 3])('aligns World flow chart brushing by bucket key for Temporal Diff with end count %s', async endTotal => {
    stubWorldFlowCanvas()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input.toString()
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_794_700_000,
          data: {
            source: 'world_memory_db',
            ledger_state: 'available',
            inventory: { ledger_sha256: 'mvcc-sha-1', claims_count: 2, facts_count: 2, conflicts_count: 0, excluded_count: 0 },
            claims: [
              { claim_id: 'wf-1', claim: 'Claim A', stage: 'canonical', supporting_keepers: ['atlas'], support_count: 1, has_source_bound: false, category: 'constraint', scope: 'workspace', facets: [], revision: 1 },
              { claim_id: 'wf-2', claim: 'Claim B', stage: 'consolidated', supporting_keepers: ['atlas'], support_count: 1, has_source_bound: false, category: 'fact', scope: 'workspace', facets: [], revision: 2 },
            ],
            edges: [],
            active_conflicts: [],
            briefing: { status: 'current', text: 'Synced', source_ids_count: 2 },
            recent_batches: { status: 'available', error: null, last_committed_seq: 3, committed_changes_count: 3, incomplete_batches_count: 0, aborted_batches_count: 0, recent_changes: [] },
            librarian_writers: { writers: 'running', error: 0, warn: 0, keepers: [] },
          },
        }))
      }
      if (url.includes('/api/v1/memory/diff')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_794_700_000,
          data: {
            scope: { kind: 'world' },
            source: 'world_memory_db', observed_rev: 4, history: { missing_evidence: 0 },
            range: {
              window: '24h', from_rev: null, to_rev: 4, end_total: endTotal,
              from_unix: Date.UTC(2026, 11, 1) / 1000, to_unix: Date.UTC(2026, 11, 2) / 1000,
            },
            counts: { total_claims_now: 3, added: 3, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
            retrieval_heat: {
              status: 'incomplete', inventory_unavailable: false,
              failed_event_sources: 1, failed_snapshots: 0, unreadable_event_lines: 0,
            },
            revisions: [
              { rev: 1, op: 'added', recorded_at: '2026-12-01T09:10:00Z' },
              { rev: 2, op: 'added', recorded_at: '2026-12-01T10:20:00Z' },
              { rev: 3, op: 'added', recorded_at: '2026-12-01T11:45:00Z' },
            ],
            added: [
              { seq: 1, fact_id: 'wf-09', claim_text: 'Item at 09:10', recorded_at: '2026-12-01T09:10:00Z' },
              { seq: 2, fact_id: 'wf-10', claim_text: 'Item at 10:20', recorded_at: '2026-12-01T10:20:00Z' },
              { seq: 3, fact_id: 'wf-11', claim_text: 'Item at 11:45', recorded_at: '2026-12-01T11:45:00Z' },
            ],
            updated: [],
            retracted: [],
            unparseable_timestamps: 0,
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    await renderDive(container)

    await vi.waitFor(() => expect(container.querySelector('[data-testid="world-mg-shell"]')).not.toBeNull())
    container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!.click()
    await vi.waitFor(() => expect(container.querySelector('.u-over')).not.toBeNull())

    const chart = container.querySelector('.uplot-host')!
    expect(chart.querySelector('.u-legend')?.textContent?.includes('전체')).toBe(endTotal !== null)
    expect(chart.textContent?.includes('증감만 표시합니다')).toBe(endTotal === null)

    // Open Temporal Diff tab (Added subtab active by default)
    const diffTab = [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')]
      .find((b) => b.textContent?.includes('바뀐 기억'))!
    diffTab.click()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="memory-diff-entry"]')).toHaveLength(3))
    expect(container.textContent).toContain('기록을 다 읽지 못함')

    const over = container.querySelector<HTMLElement>('.u-over')!
    const width = Number.parseFloat(over.style.width) || 400
    vi.spyOn(over, 'getBoundingClientRect').mockReturnValue({
      left: 0, top: 0, right: width, bottom: 160, width, height: 160, x: 0, y: 0, toJSON() { return {} },
    })

    const dragFraction = (startFrac: number, endFrac: number) => {
      const x1 = Math.round(width * startFrac)
      const x2 = Math.round(width * endFrac)
      over.dispatchEvent(new MouseEvent('mouseenter', { clientX: x1, clientY: 20, bubbles: true }))
      over.dispatchEvent(new MouseEvent('mousedown', { button: 0, clientX: x1, clientY: 20, bubbles: true }))
      over.dispatchEvent(new MouseEvent('mousemove', { clientX: x2, clientY: 20, movementX: x2 - x1, movementY: 0, bubbles: true }))
      document.dispatchEvent(new MouseEvent('mouseup', { button: 0, clientX: x2, clientY: 20, bubbles: true }))
    }

    // 1) Full-chart drag across [09:00, 11:00] retains ALL 3 items (including 11:45 in the last bucket)
    dragFraction(0, 1)
    await vi.waitFor(() => expect(container.querySelector('[data-testid="uplot-brush-active"]')).not.toBeNull())
    expect(container.querySelectorAll('[data-testid="memory-diff-entry"]')).toHaveLength(3)
    // Unfiltered World Graph MUST NOT show '차트 시간 범위 필터 적용 중' banner
    expect(container.querySelector('[data-testid="world-mg-shell"] [data-testid="mg-brush-banner"]')).toBeNull()

    // 2) Tight drag around the middle 10:00 point (~09:50..10:10) keeps ONLY the 10:20 item
    dragFraction(0.42, 0.58)
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="memory-diff-entry"]')).toHaveLength(1))
    expect(container.querySelector('[data-testid="memory-diff-entry"]')?.textContent).toContain('Item at 10:20')
    expect(container.querySelector('[data-testid="world-mg-shell"] [data-testid="mg-brush-banner"]')).toBeNull()
  })
})
