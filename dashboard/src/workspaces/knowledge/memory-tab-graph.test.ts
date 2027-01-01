// @vitest-environment jsdom

import { act, fireEvent, within, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import * as clipboard from '../../components/common/copyable-code'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests, setTimeWindow, timeWindow, type TimeWindow } from '../../core/time-window'
import { MEMORY_ANALYSIS_PATH, MEMORY_JOB_PATH, MEMORY_RELATIONS_PATH, modelJobPath } from '../../routes/paths'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation, graphqlVariables } from '../../test-support/graphql-request'
import { CURATOR_PATH, isCuratorStatus, navigateMemory, openMemoryDetails, reconnectMemoryTab } from '../../test-support/memory-tab'
import { renderInShell } from '../../test-support/relay-shell'
import { addedEdge, claimChange, fakeWorldLog } from '../../test-support/world-log-graphql'
import { isWorldMemoryGraphql, type WorldMemorySaid, worldMemoryGraphqlBody } from '../../test-support/world-memory-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { workspaceEntry } from '../registry'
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

type WorldLog = ReturnType<typeof fakeWorldLog>
const pathname = (input: RequestInfo | URL) =>
  new URL(input instanceof Request ? input.url : String(input), window.location.origin).pathname

/** Answers the tab: the map as `world` tells it, and the World log. `held` keeps an answer of the log back. */
function serveWorld(
  world: () => WorldMemorySaid,
  log: WorldLog,
  held: (asked: Readonly<Record<string, unknown>>) => Promise<void> | undefined = () => undefined,
  curator: () => unknown = () => null,
) {
  const request = vi.fn<typeof fetch>(async (input, init) => {
    if (isCuratorStatus(input)) return jsonResponse({ owner: await curator() })
    if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody(world()))
    if (!log.asks(input, init)) return jsonResponse({ error: 'unexpected memory request' }, 404)
    await held(graphqlVariables(input, init) ?? {})
    return log.answer(input, init)
  })
  globalThis.fetch = request
  return request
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
  const claims = publicKeepers.map((keeper) => ({
    claimId: keeper, claim: `Public claim from ${keeper}`, supportingKeepers: [keeper],
  }))
  const log = fakeWorldLog()
  globalThis.fetch = vi.fn<typeof fetch>(async (input, init) => {
    const url = new URL(String(input), window.location.origin)
    if (url.pathname === CURATOR_PATH) return jsonResponse({ owner: null })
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
      return jsonResponse(worldMemoryGraphqlBody({ claims }))
    }
    return log.answer(input, init)
  })
  return { requests, roster }
}

/** The period is picked in the top bar, for every screen at once. */
const pickPeriod = (window: TimeWindow) => act(async () => { setTimeWindow(window) })

async function renderMemoryTab(container: HTMLDivElement) {
  await act(async () => {
    renderInShell(html`<${RoutedScreen} screen=${MemoryTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
  })
}

async function renderDive(container: HTMLDivElement) {
  await renderMemoryTab(container)
  await openMemoryDetails(container)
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
  fireEvent.change(select)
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

  beforeEach(async () => {
    // Every reading may draw its flow. The chart program asks matchMedia as it loads, and a load that
    // failed stays failed for the whole file, so it is loaded while the stand-in is there.
    stubWorldFlowCanvas()
    await import('uplot')
    container = document.createElement('div')
    document.body.appendChild(container)
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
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

  it('reads the Curator on reconnect even when the shared memory is unchanged', async () => {
    const owner = (classification: Record<string, string>) => ({
      pending: false, set_aside: 0, activity: { kind: 'waiting' },
      last_pass: { ended_at: '2026-12-28T00:01:00Z', outcome: { kind: 'ended', classification } },
    })
    let finish!: () => void
    const held = new Promise<void>(resolve => { finish = resolve })
    const status = vi.fn<() => unknown>()
      .mockReturnValueOnce(owner({ kind: 'host_failed', detail: 'the ledger is locked' }))
      .mockImplementation(() => held.then(() => owner({ kind: 'drained' })))
    serveWorld(() => ({ claims: [{ claimId: 'stable', claim: 'Active shared text' }] }),
      fakeWorldLog(), undefined, status)
    await renderDive(container)
    const view = within(container)
    await view.findByText(/the ledger is locked/)
    const refresh = () => view.getByRole('button', { name: '공유 기억 정리 상태 새로고침' })
    expect(status).toHaveBeenCalledTimes(1)
    await reconnectMemoryTab()
    expect(status).toHaveBeenCalledTimes(2)
    expect(refresh().getAttribute('aria-disabled')).toBe('true')
    expect(view.queryByText(/the ledger is locked/)).toBeNull()
    expect(view.queryByLabelText('공유 기억 정리 상세')).toBeNull()
    await act(async () => { finish(); await held })
    const completed = await view.findByText(/읽은 기억의 검토를 마쳤습니다/)
    expect(completed.closest('dd')).not.toBeNull()
    expect(refresh().getAttribute('aria-disabled')).toBe('false')
    expect(view.queryByText(/the ledger is locked/)).toBeNull()
  })

  it('uses the active route for the map, list and jobs on the same screen across session changes', async () => {
    resetRouterForTests(MEMORY_ANALYSIS_PATH)
    serveWorld(() => ({ claims: [{ claimId: 'stable', claim: 'Shared text' }] }), fakeWorldLog())
    await renderMemoryTab(container)
    const view = within(container)
    const exit = () => view.queryByRole('button', { name: '← 기억 목록으로' })
    const list = await view.findByRole('region', { name: '공유 기억 읽기' })
    expect(exit()).toBeNull()
    await navigateMemory(MEMORY_RELATIONS_PATH)
    expect(exit()).toBeTruthy()
    expect(view.queryByRole('region', { name: '공유 기억 읽기' })).toBeNull()
    await navigateMemory(MEMORY_JOB_PATH)
    expect(exit()).toBeNull()
    await navigateMemory(MEMORY_RELATIONS_PATH)
    expect(exit()).toBeTruthy()
    await act(async () => { bumpSessionEpoch() })
    expect(exit()).toBeTruthy()
    await navigateMemory(MEMORY_ANALYSIS_PATH)
    expect(exit()).toBeNull()
    await openMemoryDetails(container)
    expect(window.location.hash).toBe('#' + MEMORY_RELATIONS_PATH)
    fireEvent.click(exit()!)
    expect(window.location.hash).toBe('#' + MEMORY_ANALYSIS_PATH)
    expect(list.isConnected).toBe(false)
    expect(view.getByRole('region', { name: '공유 기억 읽기' })).toBeTruthy()
  })

  it('reads changes per claim and opens its exact map or recorded version on demand', async () => {
    vi.spyOn(Element.prototype, 'clientWidth', 'get').mockReturnValue(1100)
    vi.spyOn(Element.prototype, 'clientHeight', 'get').mockReturnValue(600)
    const prepareGraph = vi.spyOn(graphModel, 'prepareWorldRelationGraph')
    serveWorld(() => ({ claims: [
      { claimId: 'stable', claim: 'Active shared text', supportingKeepers: ['alpha', 'beta'] },
      { claimId: 'same-text', claim: 'Active shared text', supportingKeepers: ['alpha'] },
    ] }), fakeWorldLog([
      claimChange({ seq: 2, at: '2026-12-02T02:00:00Z', kind: 'ADDED', claimId: 'same-text', claim: 'Active shared text' }),
      claimChange({ seq: 3, at: '2026-12-02T03:00:00Z', claimId: 'stable', claim: 'Earlier wording' }),
      claimChange({ seq: 4, at: '2026-12-02T04:00:00Z', claimId: 'stable', claim: 'Latest revision', previousClaim: 'Earlier wording' }),
      claimChange({ seq: 5, at: '2026-12-02T05:00:00Z', kind: 'RETRACTED', claimId: 'retired', claim: 'Withdrawn claim' }),
    ]))
    await renderMemoryTab(container)
    const view = within(container)
    const reading = within(await view.findByRole('region', { name: '공유 기억 읽기' }))
    const titles = () => reading.getAllByRole('heading', { level: 2 }).map(h => h.textContent)
    await reading.findByRole('heading', { name: 'Latest revision' })
    expect(titles()).toEqual(['Withdrawn claim', 'Latest revision', 'Active shared text'])
    expect(prepareGraph).not.toHaveBeenCalled()
    const withdrawn = reading.getByRole('heading', { name: 'Withdrawn claim' }).closest('li')!
    expect(within(withdrawn).queryByRole('button', { name: '이 기억의 관계' })).toBeNull()
    await act(async () => { fireEvent.click(within(withdrawn).getByRole('button', { name: '변경 원문' })) })
    const history = await view.findByRole('region', { name: '공유 기억 연대기' })
    await vi.waitFor(() => expect(history.querySelector('[aria-current="true"]')?.textContent).toContain('Withdrawn claim'))
    fireEvent.click(view.getByRole('button', { name: '← 기억 목록으로' }))
    fireEvent.click(reading.getByRole('button', { name: '변화가 잦은 기억' }))
    expect(titles()).toEqual(['Latest revision', 'Withdrawn claim'])
    const revised = within(reading.getByRole('heading', { name: 'Latest revision' }).closest('li')!)
    expect(revised.getByText('Earlier wording', { exact: false })).toBeTruthy()
    const toMap = revised.getByRole('button', { name: '이 기억의 관계' })
    await act(async () => { fireEvent.click(toMap) })
    await vi.waitFor(() => expect(view.getByTestId('mg-inspector').textContent).toContain('Active shared text'))
    expect(prepareGraph).toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '← 기억 목록으로' }))
    await vi.waitFor(() => expect(document.activeElement).toBe(toMap))
    expect(titles()[0]).toBe('Latest revision')
    fireEvent.click(reading.getByRole('button', { name: '현재 참여 Keeper순' }))
    expect(titles()).toEqual(['Active shared text', 'Active shared text'])
    expect(reading.getByText('현재 참여 2명 · alpha, beta')).toBeTruthy()
  })

  it('reads the dated from-memory in a conflict and opens its live edition separately', async () => {
    let read = 12
    const log = fakeWorldLog([addedEdge({ seq: 13, at: '2026-12-02T05:00:00Z', fromFactId: 'from',
      endpoints: { toFactId: 'to', fromClaim: 'Observed at sea', toClaim: 'Disputed on land' } })])
    serveWorld(() => ({
      log: { __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: read },
      claims: [{ claimId: 'from', claim: 'Revised at port' }, { claimId: 'to', claim: 'Later on land' }],
      edges: [{ fromFactId: 'from', toFactId: 'to', kind: 'CONTRADICTS', createdSeq: 13 }],
    }), log)
    await renderMemoryTab(container)
    const view = within(container)
    const reading = within(await view.findByRole('region', { name: '공유 기억 읽기' }))
    const withheld = /지도와 변경 기록의 조회 시점이 일치할 때까지/
    await reading.findByText(withheld)
    expect(reading.queryByRole('heading', { name: 'Observed at sea' })).toBeNull()
    expect(reading.queryByRole('heading', { name: 'Revised at port' })).toBeNull()
    expect(reading.queryByText(/연결된 기억의 원문을 확인할 수 없습니다/)).toBeNull()
    read = log.observedRev
    await reconnectMemoryTab()
    const heading = await reading.findByRole('heading', { name: 'Observed at sea' })
    expect(reading.queryByText(withheld)).toBeNull()
    const row = within(heading.closest('li')!)
    expect(row.getByText(/Disputed on land/)).toBeTruthy()
    expect(reading.queryByText('Revised at port')).toBeNull()
    await act(async () => { fireEvent.click(row.getByRole('button', { name: '이 기억의 관계' })) })
    await vi.waitFor(() => expect(view.getByTestId('mg-inspector').textContent).toContain('Revised at port'))
    expect(view.getByRole('group', { name: '현재 선택' }).textContent).toContain('Observed at sea')
  })

  it.each([
    {
      source: 'changes whose evidence is gone',
      missingEvidence: 3,
      recorded: [],
      notice: '이 기간에 원문 근거가 없는 변경 3건.',
    },
    {
      source: 'a recorded public relation with a retired endpoint',
      missingEvidence: 0,
      recorded: [addedEdge({ seq: 8, at: '2026-12-02T06:00:00Z', fromFactId: 'retired-endpoint-id' })],
      notice: '이 기간의 공개 관계 추가 1건은 연결된 기억의 원문을 확인할 수 없습니다.',
    },
  ])('shows partial history in the reading list for $source', async ({ missingEvidence, recorded, notice }) => {
    const log = fakeWorldLog([
      claimChange({ seq: 1, at: '2026-11-28T06:00:00Z', kind: 'ADDED', claimId: 'earlier', claim: '지난주에 기록한 문장' }),
      ...recorded,
    ])
    log.missingEvidence = missingEvidence
    serveWorld(() => ({ claims: [], edges: [], log: {
      __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: log.observedRev,
    } }), log)
    await renderMemoryTab(container)
    const reading = within(await within(container).findByRole('region', { name: '공유 기억 읽기' }))
    await reading.findByText(notice)
    expect(reading.getByText('확인 가능한 변경 기록에서 이 조건에 맞는 기억을 찾지 못했습니다.')).toBeTruthy()
    expect(reading.queryByText(/공유 기억의 변화가 없습니다/)).toBeNull()
    fireEvent.click(reading.getByRole('button', { name: '변화가 잦은 기억' }))
    expect(reading.getByText(notice)).toBeTruthy()
    expect(reading.queryByText(/공개 관계 추가가 없습니다/)).toBeNull()
    fireEvent.click(reading.getByRole('button', { name: '최근 변화' }))
    await pickPeriod('7d')
    await reading.findByRole('heading', { name: '지난주에 기록한 문장' })
    expect(reading.getByText(notice)).toBeTruthy()
    expect(container.textContent).not.toContain('retired-endpoint-id')
  })

  it('opens the latest World link, keeps current and linked revisions distinct, and refuses unrelated history', async () => {
    resetRouterForTests('/knowledge/memory?claim=wf-first')
    const historical = 'Historic calibration'
    const original = 'Original calibration'
    const log = fakeWorldLog([
      claimChange({ seq: 36, at: '2026-11-20T09:00:00Z', kind: 'ADDED', claimId: 'wf-linked', claim: original, revision: 1 }),
      claimChange({ seq: 37, at: '2026-12-02T09:00:00Z', claimId: 'wf-linked', claim: historical, previousClaim: original, revision: 2 }),
    ])
    let changeAnswers = Promise.resolve()
    const request = serveWorld(
      () => ({ claims: [{ claimId: 'wf-linked', claim: 'Current calibration', revision: 3 }] }),
      log, ({ seq }) => seq === undefined ? undefined : changeAnswers,
    )
    await renderMemoryTab(container)
    await navigateMemory('/knowledge/memory?claim=wf-linked&claim_revision=2&claim_seq=37')
    const view = within(container)
    const link = () => within(view.getByRole('region', { name: '연결된 공유 기억' }))
    expect(await vi.waitFor(() => link().getByText('현재 지도 · 버전 3'))).toBeDefined()
    expect(link().getByText('링크 버전 2')).toBeDefined()
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    const record = await view.findByRole('region', { name: '연결된 변경 기록' })
    expect(within(record).getByText(historical)).toBeDefined()
    expect(within(record).getByText('r37')).toBeDefined()

    await pickPeriod('30d')
    // The reading list stays in the DOM while the dive is open; read the dive's chronology.
    const earlierRow = await within(await view.findByRole('region', { name: '공유 기억 연대기' }))
      .findByText(original, { selector: 'h6' })
    expect(earlierRow.closest('.wc-entry')?.getAttribute('aria-current')).toBeNull()
    expect(within(record).getByText(historical).closest('.wc-entry')?.getAttribute('aria-current')).toBe('true')
    // Both periods have the change, and it is asked for alone as well: a later answer about the period can lack it.
    expect(new Set(log.askedChanges())).toEqual(new Set([37]))
    await pickPeriod('24h')
    await vi.waitFor(() => expect(view.queryByText(original, { selector: 'h6' })).toBeNull())

    await navigateMemory('/knowledge/memory?claim=wf-linked&claim_revision=1&claim_seq=36')
    await view.findByText('링크 버전 1')
    let release = () => {}
    changeAnswers = new Promise((resolve) => { release = resolve })
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    await link().findByRole('button', { name: '변경 기록을 불러오는 중…' })
    await act(async () => { fireEvent.click(link().getByRole('button', { name: '현재 지도 열기' })) })
    await view.findByRole('tab', { name: '관계도', selected: true })
    await act(async () => { release() })
    expect(view.getByRole('tab', { name: '관계도', selected: true })).toBeDefined()

    changeAnswers = new Promise((resolve) => { release = resolve })
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    const categoryTab = view.getByRole('tab', { name: '카테고리' })
    act(() => { categoryTab.focus() })
    await act(async () => { fireEvent.click(categoryTab) })
    await view.findByRole('tab', { name: '카테고리', selected: true })
    await act(async () => { release(); await changeAnswers })
    await view.findByText(original, { selector: 'strong' })
    expect(view.getByRole('tab', { name: '카테고리', selected: true })).toBe(document.activeElement)
    fireEvent.click(view.getByRole('tab', { name: '연대기' }))
    expect(within(await view.findByRole('region', { name: '연결된 변경 기록' })).getByText(original)).toBeDefined()
    expect(new Set(log.askedChanges())).toEqual(new Set([37, 36]))

    await navigateMemory('/knowledge/memory')
    await vi.waitFor(() => expect(view.queryByRole('region', { name: '연결된 변경 기록' })).toBeNull())
    expect(view.queryByRole('region', { name: '연결된 공유 기억' })).toBeNull()

    // The number is right and the version is not: the change of another version is not shown for it.
    await navigateMemory('/knowledge/memory?claim=wf-linked&claim_revision=9&claim_seq=37')
    await view.findByText('링크 버전 9')
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    expect(await link().findByText('공개 변경 기록에서 이 버전을 확인할 수 없습니다.')).toBeDefined()
    expect(view.queryByRole('region', { name: '연결된 변경 기록' })).toBeNull()

    const worldReads = () => request.mock.calls.filter(([url]) => isWorldMemoryGraphql(url)).length
    const previousWorldReads = worldReads()
    act(() => { resourceCache.invalidateKey('kn:memory:world') })
    await navigateMemory('/knowledge/memory?claim=wf-retired&claim_revision=1&claim_seq=12')
    await view.findByTestId('world-memory-link-unavailable')
    expect(worldReads()).toBe(previousWorldReads + 1)
    fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    expect(await link().findByText('공개 변경 기록에서 이 버전을 확인할 수 없습니다.')).toBeDefined()
    expect(view.queryByRole('region', { name: '연결된 변경 기록' })).toBeNull()
    fireEvent.click(link().getByRole('button', { name: '연결된 공유 기억 닫기' }))
    expect(view.queryByRole('region', { name: '연결된 공유 기억' })).toBeNull()
    expect(log.faults).toEqual([])
  })

  it('keeps the reply origin independent of the visited memory and its pending history', async () => {
    resetRouterForTests('/knowledge/memory?claim=wf-origin&claim_revision=2&claim_seq=42')
    const origin = { claimId: 'wf-origin', claim: 'Current reply source', revision: 3 }
    const neighbor = { claimId: 'wf-neighbor', claim: 'Related observation', revision: 1 }
    let currentRevision = origin.revision
    let releaseHistory = () => {}
    const historyPending = new Promise<void>((resolve) => { releaseHistory = resolve })
    serveWorld(() => ({
      claims: [{ ...origin, revision: currentRevision }, neighbor],
      edges: [{ fromFactId: origin.claimId, toFactId: neighbor.claimId, kind: 'REFINES', createdSeq: 50 }],
    }), fakeWorldLog([
      claimChange({ seq: 42, at: '2026-11-20T09:00:00Z', claimId: origin.claimId, claim: 'Reply source wording', revision: 2 }),
    ]), ({ seq }) => seq === undefined ? undefined : historyPending)
    await renderMemoryTab(container)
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

    // The map moves on. The change that the reply was made from is what it was.
    currentRevision = 4
    await reconnectMemoryTab()
    await link.findByText('현재 지도 · 버전 4')
    fireEvent.click(view.getByRole('tab', { name: '연대기' }))
    expect(within(await view.findByRole('region', { name: '연결된 변경 기록' })).getByText('Reply source wording')).toBeDefined()
    fireEvent.click(view.getByRole('tab', { name: '관계도' }))
    await inspector().findByRole('heading', { name: neighbor.claim })

    const dismiss = link.getByRole('button', { name: '연결된 공유 기억 닫기' })
    act(() => { dismiss.focus() })
    fireEvent.click(dismiss)
    expect(view.queryByRole('region', { name: '연결된 공유 기억' })).toBeNull()
    expect(inspector().getByRole('heading', { name: neighbor.claim })).toBeDefined()
    expect(document.activeElement).toBe(view.getByRole('tab', { name: '관계도', selected: true }))
  })

  it('keeps the memory a reader has open until an answer has the linked change', async () => {
    resetRouterForTests('/knowledge/memory?claim=wf-origin&claim_revision=9&claim_seq=42')
    const neighbor = { claimId: 'wf-neighbor', claim: 'Related observation', revision: 1 }
    const log = fakeWorldLog([
      claimChange({ seq: 30, at: '2026-11-20T09:00:00Z', kind: 'ADDED', claimId: 'wf-origin', claim: 'First wording', revision: 1 }),
      claimChange({ seq: 42, at: '2026-12-02T08:00:00Z', claimId: 'wf-origin', claim: 'Reply source wording', revision: 2 }),
      claimChange({ seq: 43, at: '2026-12-02T09:00:00Z', claimId: 'wf-origin', claim: 'Current reply source', revision: 3 }),
    ])
    serveWorld(() => ({
      claims: [{ claimId: 'wf-origin', claim: 'Current reply source', revision: 3 }, neighbor],
      edges: [{ fromFactId: 'wf-origin', toFactId: neighbor.claimId, kind: 'REFINES', createdSeq: 50 }],
    }), log)
    await renderMemoryTab(container)
    const view = within(container)
    const link = () => within(view.getByRole('region', { name: '연결된 공유 기억' }))
    const pressLinkedChange = () => fireEvent.click(link().getByRole('button', { name: '연결된 변경 열기' }))
    const openNeighbor = async () => {
      const inspector = within(await view.findByTestId('mg-inspector'))
      fireEvent.click(await inspector.findByRole('button', { name: /Related observation/ }))
      return inspector.findByRole('heading', { name: neighbor.claim })
    }
    const chronologyEntry = (claim: string) =>
      within(view.getByRole('region', { name: '공유 기억 연대기' })).getByText(claim, { selector: 'h6' }).closest('li')!

    // The number is in the log, and the version that goes with it is not the link's.
    const heading = await openNeighbor()
    pressLinkedChange()
    await link().findByText('공개 변경 기록에서 이 버전을 확인할 수 없습니다.')
    expect(heading.isConnected).toBe(true)
    // The reader can still pick the change of that number for what it is.
    fireEvent.click(view.getByRole('tab', { name: '연대기' }))
    fireEvent.click(within(chronologyEntry('Reply source wording')).getByRole('button', { name: /현재 기억을 지도에서 보기/ }))
    fireEvent.click(await view.findByRole('tab', { name: '연대기' }))
    expect(chronologyEntry('Reply source wording').getAttribute('aria-current')).toBe('true')

    fireEvent.click(view.getByRole('tab', { name: '관계도' }))
    await navigateMemory('/knowledge/memory?claim=wf-origin&claim_revision=1&claim_seq=30')
    await view.findByText('링크 버전 1')
    const reopened = await openNeighbor()
    log.unavailable = 'World log is locked'
    pressLinkedChange()
    await link().findByText('이 버전의 변경 기록을 불러오지 못했습니다.')
    expect(reopened.isConnected).toBe(true)
    // Finding the change later, by itself, opens nothing. Pressing again does.
    log.unavailable = null
    await reconnectMemoryTab()
    await vi.waitFor(() => expect(link().queryByText('이 버전의 변경 기록을 불러오지 못했습니다.')).toBeNull())
    expect(reopened.isConnected).toBe(true)
    pressLinkedChange()
    const record = await view.findByRole('region', { name: '연결된 변경 기록' })
    expect(within(record).getByText('First wording').closest('.wc-entry')?.getAttribute('aria-current')).toBe('true')
    expect(log.faults).toEqual([])
  })

  describe('a linked change that comes later than the press', () => {
    const neighbor = { claimId: 'wf-neighbor', claim: 'Related observation', revision: 1 }
    const origin = { claimId: 'wf-origin', claim: 'Current reply source', revision: 3 }
    const both: WorldMemorySaid = {
      claims: [origin, neighbor],
      edges: [{ fromFactId: 'wf-origin', toFactId: 'wf-neighbor', kind: 'REFINES', createdSeq: 50 }],
    }

    async function openLink(claimId: string, world: Parameters<typeof serveWorld>[0], recent: WorldLog['changes'] = []) {
      resetRouterForTests(`/knowledge/memory?claim=${claimId}&claim_revision=2&claim_seq=42`)
      let release = () => {}
      const answered = new Promise<void>((resolve) => { release = resolve })
      serveWorld(world, fakeWorldLog([
        claimChange({ seq: 42, at: '2026-11-20T09:00:00Z', claimId, claim: 'Reply source wording', revision: 2 }), ...recent,
      ]), ({ seq }) => seq === undefined ? undefined : answered)
      await renderMemoryTab(container)
      const view = within(container)
      const link = within(await view.findByRole('region', { name: '연결된 공유 기억' }))
      return {
        view,
        press: async () => {
          fireEvent.click(link.getByRole('button', { name: '연결된 변경 열기' }))
          await link.findByRole('button', { name: '변경 기록을 불러오는 중…' })
        },
        answer: async () => {
          await act(async () => { release(); await answered })
          await link.findByRole('button', { name: '연결된 변경 열기' })
        },
      }
    }

    async function pressWithNeighborOpen(world: Parameters<typeof serveWorld>[0]) {
      const opened = await openLink(origin.claimId, world)
      const { view, press } = opened
      const inspector = within(await view.findByTestId('mg-inspector'))
      fireEvent.click(await inspector.findByRole('button', { name: /Related observation/ }))
      await inspector.findByRole('heading', { name: neighbor.claim })
      fireEvent.click(view.getByRole('tab', { name: '카테고리' }))
      await press()
      return opened
    }

    it.each([
      { way: 'to another view', role: 'tab', name: '관계 행렬', at: '관계 행렬' },
      { way: 'back to the memory they had open', role: 'button', name: 'Related observation · 관계도에서 보기', at: '관계도' },
    ])('leaves a reader who went on $way', async ({ role, name, at }) => {
      const { view, answer } = await pressWithNeighborOpen(() => both)
      fireEvent.click(view.getByRole(role, { name }))
      await answer()
      expect(view.getByRole('tab', { name: at, selected: true })).toBeDefined()
      fireEvent.click(view.getByRole('tab', { name: '관계도' }))
      expect(within(view.getByTestId('mg-inspector')).getByRole('heading', { name: neighbor.claim })).toBeDefined()
    })

    it.each([
      { way: 'dragging', move: (map: Element) => {
        const drag = (type: string, clientX: number) => {
          const event = new MouseEvent(type, { bubbles: true, clientX, clientY: 120 })
          Object.defineProperty(event, 'pointerId', { value: 1 })
          fireEvent(map, event)
        }
        drag('pointerdown', 200)
        drag('pointermove', 260)
      } },
      { way: 'zooming', move: (map: Element) => { fireEvent.wheel(map, { ctrlKey: true, deltaY: -40 }) } },
    ])('leaves a reader who is $way the map', async ({ move }) => {
      const { view, press, answer } = await openLink(origin.claimId, () => both)
      const map = await view.findByTestId('mg-svg-canvas')
      vi.spyOn(map, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 840, 280))
      await press()
      move(map)
      await answer()
      expect(view.getByRole('tab', { name: '관계도', selected: true })).toBeDefined()
    })

    it('leaves a reader with the replacement of the linked memory open on the map', async () => {
      const successor = { claimId: 'wf-after', claim: 'Independently verified finding' }
      const { view, press, answer } = await openLink('wf-before', () => ({
        claims: [successor], log: { __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: 48 },
      }), [addedEdge({ seq: 48, at: '2026-12-02T03:04:05Z', fromFactId: successor.claimId, replacement: {
        predecessorFactId: 'wf-before', predecessorClaim: 'Reply source wording', successorClaim: successor.claim,
      } })])
      fireEvent.click(await view.findByRole('button', { name: '최근 대체 관계 보기' }))
      await press()
      fireEvent.click(view.getByRole('tab', { name: '관계도' }))
      const open = await within(await view.findByTestId('mg-inspector')).findByRole('heading', { name: successor.claim })
      await answer()
      expect(open.isConnected).toBe(true)
    })

    it('opens for a reader who only waited, also when the memory they had open is not shared any more', async () => {
      let world = both
      const { view, answer } = await pressWithNeighborOpen(() => world)
      world = { claims: [origin], edges: [] }
      await reconnectMemoryTab()
      await vi.waitFor(() => expect(view.queryByRole('button', { name: /Related observation/ })).toBeNull())
      await answer()
      const record = within(await view.findByRole('region', { name: '연결된 변경 기록' })).getByText('Reply source wording')
      expect(record.closest('.wc-entry')?.getAttribute('aria-current')).toBe('true')
    })
  })

  it('draws the map only when opened, and keeps it until the shared memories change', async () => {
    const drawMap = vi.spyOn(memoryDependencyLayout, 'layoutMemoryDependencies')
    let failedWriters = 0
    const claims = [
      { claimId: 'wf-source', claim: 'Measured calibration' },
      { claimId: 'wf-result', claim: 'Recorded adjustment' },
    ]
    serveWorld(() => ({
      claims, edges: [{ fromFactId: 'wf-result', toFactId: 'wf-source', kind: 'REFINES', createdSeq: 42 }],
      writers: { errorCount: failedWriters, warnCount: 0, keepers: [] },
    }), fakeWorldLog())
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
      await reconnectMemoryTab()
      await vi.waitFor(() => expect(resourceCache.observe('kn:memory:world').value)
        .toMatchObject({ stale: false, data: { world: { writers: { errorCount: failedWriters } } } }))
    }
    await readAgain()
    expect(drawMap).toHaveBeenCalledTimes(firstMapCalls)
    claims.push({ claimId: 'wf-new', claim: 'Second adjustment' })
    await readAgain()
    await vi.waitFor(() => expect(drawMap.mock.calls.length).toBeGreaterThan(firstMapCalls))
  })

  it('opens a linked public claim by exact ID and copies only its date window', async () => {
    const claims = [
      { claimId: 'wf-first', claim: '같은 문장의 기억', category: 'fact' },
      { claimId: 'wf-second', claim: '같은 문장의 기억', category: 'decision' },
    ]
    const log = fakeWorldLog()
    let releaseWorld: (() => void) | undefined
    const world = new Promise<void>((resolve) => { releaseWorld = resolve })
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      if (isCuratorStatus(input)) return jsonResponse({ owner: null })
      if (!isWorldMemoryGraphql(input)) return log.answer(input, init)
      await world
      return jsonResponse(worldMemoryGraphqlBody({ claims }))
    })
    globalThis.fetch = fetchMock
    history.replaceState(null, '', '/dashboard/?token=discard-me')
    setTimeWindow('7d')
    await navigateMemory('/knowledge/memory?claim=wf-second')
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    await renderMemoryTab(container)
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
    await navigateMemory('/knowledge/memory?claim=wf-missing')
    await view.findByTestId('world-memory-link-unavailable')
    await vi.waitFor(() => expect(view.queryByRole('group', { name: '현재 선택' })).toBeNull())
    expect(fetchMock).toHaveBeenCalledTimes(requestCount)
  })

  it('uses only published Keeper contributions for a keeper link', async () => {
    stubDirectPicker(['atlas', 'moss'], () => [])
    await navigateMemory('/knowledge/memory')
    await renderMemoryTab(container)
    await within(container).findAllByText('Public claim from atlas')
    render(null, { container })

    await navigateMemory('/knowledge/memory?keeper=atlas')
    await renderMemoryTab(container)
    const view = within(container)
    const scope = await view.findByTestId('world-memory-linked-keeper')
    expect(scope.textContent).toContain('공개 기여 1건')
    expect(view.getByRole('tab', { name: '관계도' }).getAttribute('aria-selected')).toBe('true')
    expect(view.queryByRole('group', { name: '현재 선택' })).toBeNull()
    fireEvent.click(view.getByRole('tab', { name: '연대기' }))
    expect(view.queryByTestId('world-memory-linked-keeper')).toBeNull()
    await navigateMemory('/knowledge/memory?keeper=moss')
    await vi.waitFor(() => {
      expect(view.getByRole('tab', { name: '관계도' }).getAttribute('aria-selected')).toBe('true')
      expect(view.getByTestId('world-memory-linked-keeper').textContent).toContain('공개 기여 1건')
    })
    await navigateMemory('/knowledge/memory?keeper=unlisted')
    expect((await view.findByTestId('world-memory-link-unavailable')).textContent)
      .toContain('공유 기억 기여가 없습니다')
  })

  it('pages and searches bundle filters while preserving selections outside the current page', async () => {
    const claims = Array.from({ length: 14 }, (_, index) => {
      const number = String(index).padStart(2, '0')
      return { claimId: `wf-${number}`, claim: `Bundle ${number}`, category: 'fact' }
    })
    let snapshotClaims = claims
    serveWorld(() => ({ claims: snapshotClaims }), fakeWorldLog())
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
    act(() => { toggle.focus() })
    fireEvent.click(toggle)
    snapshotClaims = claims.slice(0, 2)
    await reconnectMemoryTab()
    await vi.waitFor(() => expect(view.queryByRole('searchbox', { name: '기억 묶음 검색' })).toBeNull())
    fireEvent.click(toggle)
    expect(view.queryByRole('button', { name: /선택한 항목만/ })).toBeNull()
    expect(document.activeElement).toBe(trigger)
    expect(trigger.getAttribute('aria-expanded')).toBe('true')

    snapshotClaims = claims
    await reconnectMemoryTab()
    const reopenedSearch = await view.findByRole('searchbox', { name: '기억 묶음 검색' })
    act(() => { reopenedSearch.focus() })
    snapshotClaims = claims.slice(0, 2)
    await reconnectMemoryTab()
    await vi.waitFor(() => expect(choices().getAllByRole('button')).toHaveLength(2))
    expect(document.activeElement).toBe(reopenedSearch)

    fireEvent.input(reopenedSearch, { target: { value: 'Bundle 01' } })
    expect(choices().getAllByRole('button')).toEqual([choices().getByRole('button', { name: /^Bundle 01/ })])
    fireEvent.input(reopenedSearch, { target: { value: '' } })
    expect(choices().getAllByRole('button')).toHaveLength(2)
    expect(document.activeElement).toBe(reopenedSearch)
    const nextChoice = choices().getByRole('button', { name: /^Bundle 00/ })
    act(() => { nextChoice.focus() })
    await vi.waitFor(() => expect(view.queryByRole('searchbox', { name: '기억 묶음 검색' })).toBeNull())
    expect(document.activeElement).toBe(nextChoice)
  })

  it('opens the shared job while the writer read fails and retries just the failed status', async () => {
    resetRouterForTests(MEMORY_JOB_PATH)
    const slot = 'knowledge-fixture-measured'
    const started = '2026-12-29T03:10:30.000Z'
    const measured = () => jsonResponse({ owner: {
      pending: false, set_aside: 0, last_pass: null,
      activity: { kind: 'walking_lane', facts: 2, since: started, visit: { kind: 'search' },
        stage: { kind: 'measuring', slot_id: slot } },
    } })
    let release!: () => void
    const late = new Promise<void>(resolve => { release = resolve })
    const status = vi.fn<() => Response | Promise<Response>>()
      .mockImplementationOnce(() => jsonResponse({ error: 'temporarily unavailable' }, 503))
      .mockImplementationOnce(measured)
      .mockImplementationOnce(() => late.then(measured))
      .mockImplementation(() => jsonResponse({ owner: { phase: 'reading' } }))
    const writers = vi.fn(() => jsonResponse({ error: 'writer store unavailable' }, 503))
    const requests = vi.fn<typeof fetch>(async input => {
      if (isCuratorStatus(input)) return status()
      if (isWorldMemoryGraphql(input)) return writers()
      return jsonResponse({ error: 'unexpected query' }, 404)
    })
    globalThis.fetch = requests
    await workspaceEntry(currentRoute.peek()).preloadSubroute?.('memory', 'navigation')
    await renderMemoryTab(container)
    const view = within(container)
    const job = await view.findByRole('region', { name: '공유 기억 정리' })
    expect(within(job).getByRole('link').getAttribute('href')).toBe('#' + modelJobPath('workspace_memory_curator'))
    const retry = await within(job).findByRole('button')
    await vi.waitFor(() => expect(resourceCache.peek('kn:memory:world')?.kind).toBe('failed'))
    await vi.waitFor(() => expect(job.querySelector('.kn-notice--warn')).not.toBeNull())
    expect(status).toHaveBeenCalledTimes(1)
    const reads = writers.mock.calls.length
    expect(reads).toBeGreaterThan(0)
    await act(async () => { fireEvent.click(retry) })
    await vi.waitFor(() => expect(job.querySelector('code')?.textContent).toBe(slot))
    expect(job.querySelector('time')?.dateTime).toBe(started)
    expect(job.querySelector('.kn-notice--warn')).toBeNull()
    expect(writers).toHaveBeenCalledTimes(reads)
    expect(status).toHaveBeenCalledTimes(2)
    await act(async () => { fireEvent.click(retry) })
    await vi.waitFor(() => expect(status).toHaveBeenCalledTimes(3))
    expect(job.querySelector('time, code')).toBeNull()
    await act(async () => {
      authSession.value = makeSignedInSession({ role: 'worker', accountId: 'next-reader' })
      bumpSessionEpoch()
    })
    const next = view.getByRole('region', { name: '공유 기억 정리' })
    expect(job.isConnected).toBe(false)
    await within(next).findByRole('status')
    await act(async () => { release(); await late })
    expect(within(next).queryByRole('link')).toBeNull()
    expect(next.querySelector('time, code, data, dl')).toBeNull()
    const scopedReads = status.mock.calls.length
    await reconnectMemoryTab()
    await vi.waitFor(() => expect(status).toHaveBeenCalledTimes(scopedReads + 1))
    await within(next).findByRole('status')
    expect(requests.mock.calls.every(([input]) => isWorldMemoryGraphql(input) || isCuratorStatus(input))).toBe(true)
  })

  it('shows Librarian status without offering recovery on a shared-source server', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    const fetchMock = serveWorld(() => ({
      writers: {
        errorCount: 1, warnCount: 0,
        keepers: [{ keeper: 'atlas', state: 'STOPPED', level: 'ERROR', alarms: ['E1'], backlog: 'NO_OPEN_STORE', hasLane: null, stopReason: null, availableActs: ['RESUME'], snapshotFile: null }],
      },
    }), fakeWorldLog())

    await renderDive(container)
    await navigateMemory(MEMORY_JOB_PATH)
    const writers = () => container.querySelector('section[aria-label="기억 정리"]')
    await vi.waitFor(() => expect(writers()?.textContent).toContain('atlas'))
    expect(writers()!.querySelector('tbody button')).toBeNull()
    expect(fetchMock.mock.calls.some(([input]) => String(input).endsWith('/memory/act'))).toBe(false)
  })

  it('keeps the chronology period controls available when the current map and a history window fail', async () => {
    const log = fakeWorldLog()
    globalThis.fetch = vi.fn<typeof fetch>(async (input, init) =>
      log.asks(input, init) && graphqlVariables(input, init)?.window !== 'WINDOW_7D'
        ? log.answer(input, init) : jsonResponse({ error: 'store unavailable' }, 503))

    await renderDive(container)
    // The failed map leaves the live status and the standalone
    // chronology on the same screen. The old period must leave the DOM.
    const chronology = () => within(container).getByRole('region', { name: '공유 기억 연대기' })

    await vi.waitFor(() => expect(chronology()?.textContent).toContain('이 기간에 기록된 변경이 없습니다'))
    await pickPeriod('7d')
    await vi.waitFor(() => expect(chronology()?.textContent).toContain('변경 기록을 불러오지 못했습니다'))
    await pickPeriod('24h')
    await vi.waitFor(() => expect(chronology()?.textContent).toContain('이 기간에 기록된 변경이 없습니다'))
  })

  it('says why the server could not read the World log, and then keeps the changes it had read', async () => {
    const claim = 'Kept in view'
    const reason = 'the World log is being repaired'
    const log = fakeWorldLog([claimChange({ seq: 1, at: '2026-12-02T07:00:00Z', kind: 'ADDED', claimId: 'wf-1', claim })])
    log.unavailable = reason
    serveWorld(() => ({ claims: [{ claimId: 'wf-1', claim }] }), log)
    await renderDive(container)
    const view = within(container)
    const chronology = within(await view.findByTestId('world-memory-chronology'))

    await vi.waitFor(() => expect(container.textContent).toContain(reason))
    expect(chronology.getByText('변경 기록을 불러오지 못했습니다.')).toBeTruthy()
    expect(container.textContent).not.toContain('+0 / ~0 / -0')

    log.unavailable = null
    await reconnectMemoryTab()
    await chronology.findByText(claim)
    expect(container.textContent).not.toContain(reason)
    expect(container.textContent).toContain('+1 / ~0 / -0')

    log.unavailable = reason
    await reconnectMemoryTab()
    await vi.waitFor(() => expect(container.textContent).toContain(reason))
    expect(chronology.getByText(claim)).toBeTruthy()
    expect(container.textContent).toContain('+1 / ~0 / -0')
    expect(log.faults).toEqual([])
  })

  it('preloads the chronology for analysis but skips it for reading and hovering', async () => {
    const log = fakeWorldLog()
    serveWorld(() => ({}), log)
    await navigateMemory('/knowledge/memory')
    const { preloadSubroute: preload } = workspaceEntry(currentRoute.peek())

    await preload?.('memory', 'link_reached')
    expect(log.asked).toEqual([])
    await preload?.('memory', 'navigation')
    expect(log.asked).toEqual([])
    await navigateMemory(MEMORY_ANALYSIS_PATH)
    await preload?.('memory', 'link_reached')
    expect(log.asked).toEqual([])
    await preload?.('memory', 'navigation')
    expect(log.askedPeriods()).toEqual(['WINDOW_24H'])

    // The screen joins that read.
    await renderDive(container)
    await vi.waitFor(() => expect(container.textContent).toContain('이 기간에 기록된 변경이 없습니다'))
    expect(log.asked).toHaveLength(1)
  })

  it('reports recorded changes whose source evidence is unavailable', async () => {
    const claim = 'Confirmed policy change'
    const log = fakeWorldLog([claimChange({ seq: 53, at: '2026-11-30T07:00:00Z', claimId: 'wf-53', claim })])
    log.missingEvidence = 2
    globalThis.fetch = vi.fn<typeof fetch>(async (input, init) =>
      log.asks(input, init) ? log.answer(input, init) : jsonResponse({ error: 'store unavailable' }, 503))

    await renderDive(container)
    const chronology = () => container.querySelector('[data-testid="world-memory-chronology"]')

    await vi.waitFor(() => {
      expect(chronology()?.textContent).toContain('원문 근거가 없는 변경 2건')
      expect(chronology()?.querySelector('.wc-empty')?.textContent).toContain('원문 근거를 확인할 수 없습니다')
    })
    expect(chronology()?.textContent).not.toContain('이 기간에 기록된 변경이 없습니다')

    await pickPeriod('7d')
    await vi.waitFor(() => expect(chronology()?.textContent).toContain(claim))
    expect(chronology()?.querySelector('.wc-header-detail')?.textContent).toContain('확인 가능한 변경 기록 1건')
    expect(chronology()?.textContent).toContain('원문 근거가 없는 변경 2건')
  })

  it('keeps the exact recorded revision when visiting the current map or narrowing the period', async () => {
    const older = {
      seq: 22, at: '2026-11-27T07:00:00Z', claimId: 'wf-1',
      previousClaim: 'Required a second runtime', claim: 'Second runtime is optional',
    }
    const newer = { seq: 32, at: '2026-12-02T07:00:00Z', claimId: 'wf-1', claim: 'Use the current runtime policy' }
    serveWorld(() => ({ claims: [{ claimId: 'wf-1', claim: newer.claim, supportingKeepers: ['beta'], revision: 4 }] }),
      fakeWorldLog([claimChange(older), claimChange(newer)]))

    await renderDive(container)
    const chronology = () => container.querySelector('[data-testid="world-memory-chronology"]')
    const entry = (text: string) => [...(chronology()?.querySelectorAll('.wc-entry') ?? [])]
      .find((row) => row.querySelector('h6')?.textContent === text)
    const selected = () => chronology()?.querySelector('.wc-entry[aria-current="true"]')

    await vi.waitFor(() => expect(entry(newer.claim)).toBeDefined())
    await pickPeriod('7d')
    await vi.waitFor(() => expect(entry(older.claim)).toBeDefined())
    expect(entry(older.claim)?.querySelector('details')?.textContent).toContain(older.previousClaim)
    expect(entry(newer.claim)?.querySelector('details')).toBeNull()
    fireEvent.click(entry(older.claim)!.querySelector<HTMLButtonElement>('button')!)
    const context = () => container.querySelector('[aria-label="현재 선택"]')
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain(newer.claim)
      expect(context()?.querySelector('strong')?.textContent).toBe(older.claim)
      expect(context()?.querySelector('time')?.getAttribute('datetime')).toBe(new Date(older.at).toISOString())
    })
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-chronology"]')!)
    await vi.waitFor(() => expect(selected()?.textContent).toContain('r22'))
    expect(entry(newer.claim)?.getAttribute('aria-current')).toBeNull()

    await pickPeriod('24h')
    await vi.waitFor(() => expect(chronology()?.textContent).toContain('선택한 변경 (r22)이 현재 조회 결과에 없습니다.'))
    expect(entry(newer.claim)).toBeDefined()
    expect(selected()).toBeNull()
    await pickPeriod('7d')
    await vi.waitFor(() => expect(selected()?.textContent).toContain('r22'))

    fireEvent.click(context()!.querySelector<HTMLButtonElement>('[aria-label="선택한 기억 또는 변경 지우기"]')!)
    await vi.waitFor(() => expect(context()).toBeNull())
    expect(document.activeElement).toBe(container.querySelector('[data-testid="mg-tab-chronology"]'))
  })

  it('opens the exact latest change of a recorded claim date while retaining the chronology scope', async () => {
    const claim = '관측을 바탕으로 전환 시점을 정했다'
    const revised = (seq: number, at: string, over: { claimId?: string; claim?: string } = {}) =>
      claimChange({ seq, at, claimId: 'source-claim', claim, ...over })
    const log = fakeWorldLog([
      claimChange({ seq: 1, at: '2026-12-02T05:00:00Z', kind: 'ADDED', claimId: 'source-claim', claim }),
      revised(6, '2026-11-29T09:30:00Z'),
      revised(7, '2026-11-30T09:30:00Z'),
      revised(8, '2026-12-01T09:30:00Z'),
      revised(9, '2026-12-02T08:30:00Z'),
      revised(10, '2026-12-02T09:30:00Z', { claim: '정확한 수정 기록' }),
      revised(99, '2026-12-02T09:30:00Z', { claimId: 'same-name', claim: '정확한 수정 기록' }),
    ])
    log.missingEvidence = 2
    serveWorld(() => ({
      claims: ['source-claim', 'same-name'].map((claimId) => ({ claimId, claim, category: 'fact' })),
    }), log)
    await renderDive(container)
    const world = within(container)
    const chronology = () => within(world.getByRole('region', { name: '공유 기억 연대기' }))
    await vi.waitFor(() => expect(chronology().getByText(/최근 24시간/)).toBeDefined())
    await pickPeriod('7d')
    await vi.waitFor(() => expect(chronology().getByText(/최근 7일/)).toBeDefined())
    const kind = chronology().getByRole('combobox', { name: '변경 유형' }) as HTMLSelectElement
    kind.value = 'added'
    fireEvent.change(kind)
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
    fireEvent.change(kind)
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
      { claimId: 'wf-fact', claim: 'Observed fact', category: 'fact' },
      { claimId: 'wf-rule', claim: 'Operating rule', category: 'constraint' },
    ]
    serveWorld(() => ({ claims: facts.map((fact) => ({ ...fact })) }), fakeWorldLog([
      ...Array.from({ length: 14 }, (_, index) => claimChange({
        seq: index + 1, at: `2026-12-02T08:${String(40 - index).padStart(2, '0')}:00Z`, claimId: 'wf-fact', claim: `Observed change ${index + 1}`,
      })),
      claimChange({ seq: 15, at: '2026-12-02T08:40:00Z', claimId: 'wf-rule', claim: 'Rule updated' }),
    ]))

    await renderDive(container)
    const view = within(container)
    const scope = within(await within(await view.findByTestId('world-mg-shell'))
      .findByRole('region', { name: '공유 기억 연대기' }))
    const category = await scope.findByRole<HTMLSelectElement>('combobox', { name: '현재 기억의 카테고리' })
    const readPage = (chronology: typeof scope) => within(chronology.getByRole('group', { name: '연대기 페이지' }))
      .getByRole('status').textContent
    category.value = 'fact'
    fireEvent.change(category)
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

    await act(async () => { bumpSessionEpoch() })
    await within(container).findByRole('button', { name: '← 기억 목록으로' })
    await vi.waitFor(() => {
      const next = within(within(view.getByTestId('world-mg-shell'))
        .getByRole('region', { name: '공유 기억 연대기' }))
      expect(next.getByRole('combobox', { name: '현재 기억의 카테고리' })).toHaveProperty('value', '')
      expect(readPage(next)).toBe('1–12 / 15')
    })
  })

  it('opens the private roster lazily and refreshes the selected record before reading the reverse direction', async () => {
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
    act(() => { summary.focus() })
    await act(async () => { fireEvent.click(summary) })
    expect(record.open).toBe(true)
    expect(record.querySelector('code')?.textContent).toBe('from-own-birch-to-own-cedar')
    expect(requests).toHaveBeenCalledExactlyOnceWith('own-cedar', 'own-birch')

    settled = true
    await reconnectMemoryTab()
    await privateView.findByText('완료')
    expect(roster).toHaveBeenCalledTimes(2)
    expect(requests.mock.calls).toEqual([['own-cedar', 'own-birch'], ['own-cedar', 'own-birch']])
    expect(record.isConnected && record.open).toBe(true)
    expect(record.querySelectorAll('time')[2]?.dateTime).toBe(new Date(1_796_200_020_000).toISOString())
    expect(document.activeElement).toBe(summary)

    await act(async () => { fireEvent.click(privateView.getByRole('button', { name: 'own-cedar에서 own-birch(으)로 보낸 요청' })) })
    await vi.waitFor(() => expect(requests.mock.calls).toEqual([
      ['own-cedar', 'own-birch'], ['own-cedar', 'own-birch'], ['own-birch', 'own-cedar'],
    ]))
  })

  it('seeds only authorized public choices and leaves public comparison independent of the private picker', async () => {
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
    let release!: (names: readonly string[]) => void
    const previous = new Promise<readonly string[]>((resolve) => { release = resolve })
    let active = previous
    const { roster, requests } = stubDirectPicker([], () => active)
    await renderDive(container)
    const comparison = await openKeeperComparison(container)
    fireEvent.click(await comparison.findByRole('button', { name: '직접 요청' }))
    await vi.waitFor(() => expect(roster).toHaveBeenCalledTimes(1))
    active = Promise.resolve(['replacement-birch', 'replacement-elm'])
    await act(async () => {
      authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-replacement' })
      bumpSessionEpoch()
    })
    await within(container).findByRole('button', { name: '← 기억 목록으로' })
    const view = within(container)
    await vi.waitFor(() => expect(view.queryByRole('region', { name: PRIVATE_COMPARE })).toBeNull())
    const reopened = await openKeeperComparison(container)
    fireEvent.click(await reopened.findByRole('button', { name: '직접 요청' }))
    const next = within(await reopened.findByRole('region', { name: PRIVATE_COMPARE }))
    await vi.waitFor(() => expect(keeperOptionValues(next).sort()).toEqual(['replacement-birch', 'replacement-elm']))
    await act(async () => {
      release(['former-owner'])
      await previous
    })
    expect(next.queryByRole('option', { name: 'former-owner' })).toBeNull()
    expect(next.getByRole('combobox', { name: '첫 번째 Keeper' })).toHaveProperty('value', '')
    expect(requests).not.toHaveBeenCalled()
  })

  it('keeps the dated replacement selected while switching map endpoints and returning to its record', async () => {
    let priorIsPublic = true
    const log = fakeWorldLog([addedEdge({ seq: 48, at: '2026-12-02T03:04:05Z', fromFactId: 'wf-after',
      endpoints: { toFactId: 'wf-before', fromClaim: 'Verified finding', toClaim: 'Original assumption' } })])
    serveWorld(() => ({
      log: { __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: log.observedRev },
      claims: [
        { claimId: 'wf-after', claim: 'Verified finding' },
        ...(priorIsPublic ? [{ claimId: 'wf-before', claim: 'Original assumption' }] : []),
      ],
      edges: priorIsPublic ? [{ fromFactId: 'wf-after', toFactId: 'wf-before', kind: 'SUPERSEDES', createdSeq: 48 }] : [],
    }), log)
    await renderDive(container)
    const world = within(container)
    fireEvent.click(await world.findByRole('button', { name: '현재 기억을 지도에서 보기' }))
    const route = await world.findByRole('region', { name: '선택한 대체 관계' })
    const prior = within(route).getByRole('button', { name: '이전 기억 Original assumption' })
    const successor = within(route).getByRole('button', { name: '대체한 기억 Verified finding' })
    await vi.waitFor(() => expect(document.activeElement).toBe(route))
    expect(route.querySelector('time')?.dateTime).toBe('2026-12-02T03:04:05.000Z')
    expect(successor.getAttribute('aria-pressed')).toBe('true')
    act(() => { prior.focus() })
    fireEvent.click(prior)
    await vi.waitFor(() => expect(prior.getAttribute('aria-pressed')).toBe('true'))
    expect(document.activeElement).toBe(prior)
    expect(within(route).getByLabelText('리비전 48')).toBeDefined()
    fireEvent.click(within(route).getByRole('button', { name: '연대기에서 기록 보기' }))
    const record = await world.findByRole('region', { name: '선택한 관계 기록' })
    expect(record.querySelector('time')?.dateTime).toBe(route.querySelector('time')?.dateTime)
    expect(within(record).getByLabelText('리비전 48')).toBeDefined()
    expect(document.activeElement).toBe(record)
    expect(log.askedChanges()).toEqual([48])

    fireEvent.click(within(record).getByRole('button', { name: '현재 기억을 지도에서 보기' }))
    const reopened = await world.findByRole('region', { name: '선택한 대체 관계' })
    await vi.waitFor(() => expect(document.activeElement).toBe(reopened))
    priorIsPublic = false
    await reconnectMemoryTab()
    await vi.waitFor(() => {
      expect(world.queryByRole('region', { name: '선택한 대체 관계' })).toBeNull()
      expect(document.activeElement).toBe(world.getByRole('tab', { name: '관계도' }))
    })
  })

  it('keeps a picked relation on screen once it is older than the period', async () => {
    const log = fakeWorldLog([addedEdge({ seq: 48, at: '2026-12-01T10:30:00Z', fromFactId: 'wf-after',
      endpoints: { toFactId: 'wf-before', fromClaim: 'Verified finding', toClaim: 'Original assumption' } })], '2026-12-02T10:00:00Z')
    let changeAnswers = Promise.resolve()
    serveWorld(() => ({
      log: { __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: log.observedRev },
      claims: [
        { claimId: 'wf-after', claim: 'Verified finding' },
        { claimId: 'wf-before', claim: 'Original assumption' },
      ],
      edges: [{ fromFactId: 'wf-after', toFactId: 'wf-before', kind: 'SUPERSEDES', createdSeq: 48 }],
    }), log, ({ seq }) => seq === undefined ? undefined : changeAnswers)
    await renderDive(container)
    const world = within(container)
    fireEvent.click(await world.findByRole('button', { name: '현재 기억을 지도에서 보기' }))
    const route = await world.findByRole('region', { name: '선택한 대체 관계' })
    fireEvent.click(within(route).getByRole('button', { name: '연대기에서 기록 보기' }))
    await world.findByRole('region', { name: '선택한 관계 기록' })
    await vi.waitFor(() => expect(log.askedChanges()).toEqual([48]))

    let release = () => {}
    changeAnswers = new Promise((resolve) => { release = resolve })
    log.now = '2026-12-02T11:00:00Z'
    await reconnectMemoryTab()
    // The period has let it go, and the read of the change alone is out.
    await world.findByRole('heading', { name: '선택한 관계 기록 · 조회 기간 밖' })
    const record = () => world.getByRole('region', { name: '선택한 관계 기록' })
    expect(record().querySelector('time')?.dateTime).toBe('2026-12-01T10:30:00.000Z')
    await act(async () => { release() })
    await vi.waitFor(() => expect(log.askedChanges()).toEqual([48, 48]))
    expect(record().querySelector('time')?.dateTime).toBe('2026-12-01T10:30:00.000Z')
    expect(log.faults).toEqual([])
  })

  it('opens a retired public memory from a reply link and hides its replacement while the reads disagree', async () => {
    resetRouterForTests('/knowledge/memory?claim=wf-before&claim_revision=1&claim_seq=12')
    let worldRev = 49
    let worldLogReadable = true
    const log = fakeWorldLog([addedEdge({ seq: 48, at: '2026-12-02T03:04:05Z', fromFactId: 'wf-after', replacement: {
      predecessorFactId: 'wf-before', predecessorClaim: 'Original public assumption',
      successorClaim: 'Independently verified finding',
    } })])
    log.observedRev = worldRev
    serveWorld(() => ({
      claims: [{ claimId: 'wf-after', claim: 'Revised finding on the current map', category: 'fact', revision: 2 }],
      log: worldLogReadable
        ? { __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: worldRev }
        : { __typename: 'WorldMemoryLogUnavailable', error: 'log table locked' },
    }), log)
    await renderMemoryTab(container)
    const view = within(container)
    fireEvent.click(await view.findByRole('button', { name: '최근 대체 관계 보기' }))
    const record = await view.findByRole('region', { name: '선택한 관계 기록' })
    expect(record.querySelector('time')?.dateTime).toBe('2026-12-02T03:04:05.000Z')
    expect(document.activeElement).toBe(record)
    expect(within(record).getByText('Original public assumption')).toBeDefined()
    expect(within(record).getByText('대체한 기억 · 대체 당시 문장')).toBeDefined()
    expect(within(record).getByText('Independently verified finding')).toBeDefined()
    expect(within(record).queryByText('Revised finding on the current map')).toBeNull()

    fireEvent.click(within(record).getByRole('button', { name: '현재 기억을 지도에서 보기' }))
    const route = await view.findByRole('region', { name: '선택한 대체 관계' })
    expect(within(route).getByText('Original public assumption')).toBeDefined()
    const successorInspector = within(view.getByTestId('mg-inspector'))
    expect(successorInspector.getByRole('heading', { name: 'Revised finding on the current map' })).toBeDefined()
    expect(successorInspector.queryByRole('button', { name: '답변에 쓰인 기억 보기' })).toBeNull()
    expect(successorInspector.getByRole('button', { name: '답변의 원래 기억 보기' })).toBeDefined()
    expect(within(route).queryByRole('button', { name: /이전 기억/ })).toBeNull()
    expect(within(route).getByRole('button', { name: /대체 당시 문장.*Independently verified finding/ })
      .getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(within(route).getByRole('button', { name: '연대기에서 기록 보기' }))
    expect(document.activeElement).toBe(await view.findByRole('region', { name: '선택한 관계 기록' }))
    expect(log.askedChanges()).toEqual([48])

    worldRev += 1
    await reconnectMemoryTab()
    await vi.waitFor(() => expect(view.queryByText('Original public assumption')).toBeNull())
    expect(view.queryByRole('button', { name: '최근 대체 관계 보기' })).toBeNull()
    log.observedRev = worldRev
    await reconnectMemoryTab()
    await view.findByRole('button', { name: '최근 대체 관계 보기' })
    expect(view.getAllByText('Original public assumption')).not.toEqual([])
    // Two reads cannot agree while one of them does not say what it saw.
    worldLogReadable = false
    await reconnectMemoryTab()
    await vi.waitFor(() => {
      for (const read of ['kn:memory:world', 'kn:memory:diff:24h']) {
        expect(resourceCache.observe(read).value).toMatchObject({ kind: 'value', stale: false })
      }
    })
    expect(view.queryByText('Original public assumption')).toBeNull()
  })

  it('recovers a selected relation from dated history and follows current public visibility during refresh', async () => {
    const claims = [
      { claimId: 'wf-result', claim: 'Current result of the relation', keeper: 'atlas' },
      { claimId: 'wf-source', claim: 'Recorded public source', keeper: 'beta' },
    ].map(({ keeper, ...claim }) => ({
      ...claim, category: 'fact', supportingKeepers: [keeper],
    }))
    const log = fakeWorldLog([addedEdge({ seq: 12, at: '2026-11-28T04:00:00Z', fromFactId: 'wf-result',
      endpoints: { toFactId: 'wf-source', fromClaim: 'Result as recorded', toClaim: 'Source as recorded' } })])
    let resultIsPublic = true
    let releasePeriod: () => void = () => {}
    const periodRefresh = new Promise<void>((resolve) => { releasePeriod = resolve })
    serveWorld(() => ({
      claims: resultIsPublic ? claims : [claims[1]!],
      log: { __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: log.observedRev },
      edges: resultIsPublic ? [{
        fromFactId: 'wf-result', toFactId: 'wf-source', kind: 'REFINES', createdSeq: 12,
        reason: 'Explains relation evidence',
      }] : [],
    }), log, () => resultIsPublic ? undefined : periodRefresh)

    try {
      await renderDive(container)
      const view = within(container)
      fireEvent.click(await view.findByRole('tab', { name: '관계도' }))
      fireEvent.click(await view.findByRole('button', { name: '두 Keeper 비교' }))
      const comparison = within(await view.findByRole('region', { name: '두 Keeper 비교' }))
      const chooseKeeper = (name: string, id: string) => {
        const select = comparison.getByRole<HTMLSelectElement>('combobox', { name })
        select.value = id
        fireEvent.change(select)
      }
      chooseKeeper('첫 번째 Keeper', 'atlas')
      chooseKeeper('두 번째 Keeper', 'beta')
      fireEvent.click(await comparison.findByRole('button', { name: /기억 관계/ }))
      fireEvent.click(await comparison.findByRole('button', { name: /Recorded public source/ }))
      await vi.waitFor(() => expect(view.getByTestId('mg-inspector').textContent).toContain('Recorded public source'))
      log.unavailable = 'the World log is busy'
      fireEvent.click(await comparison.findByRole('button', { name: '관계 기록 r12 보기' }))

      let history = within(await view.findByRole('region', { name: '공유 기억 연대기' }))
      const unread = '관계 기록 r12을 조회하지 못했습니다.'
      await history.findByText(unread)
      log.unavailable = null
      await pickPeriod('7d')
      const selected = await history.findByRole('region', { name: '선택한 관계 기록' })
      expect(selected.querySelector('time')?.getAttribute('datetime')).toBe('2026-11-28T04:00:00.000Z')
      expect(selected.textContent).toContain('Explains relation evidence')
      expect(within(selected).getByText('Result as recorded')).toBeDefined()
      expect(within(selected).getByText('Source as recorded')).toBeDefined()
      expect(within(selected).queryByText('Current result of the relation')).toBeNull()
      expect(history.queryByText(unread)).toBeNull()

      await pickPeriod('24h')
      await history.findByRole('heading', { name: '선택한 관계 기록 · 조회 기간 밖' })
      expect(history.getByRole('region', { name: '선택한 관계 기록' }).querySelector('time')?.dateTime).toBe('2026-11-28T04:00:00.000Z')

      // A record that could not be read again stays, and says that it is the earlier one.
      const kept = /이 기록을 다시 읽지 못했습니다.*the World log is busy/
      log.unavailable = 'the World log is busy'
      await reconnectMemoryTab()
      await within(history.getByRole('region', { name: '선택한 관계 기록' })).findByText(kept)
      expect(history.getByRole('region', { name: '선택한 관계 기록' }).textContent).toContain('Explains relation evidence')
      log.unavailable = null
      await reconnectMemoryTab()
      await vi.waitFor(() => expect(history.queryByText(kept)).toBeNull())
      await pickPeriod('7d')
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
      log.changes = []
      await reconnectMemoryTab()
      await vi.waitFor(() => {
        const pinned = history.getByRole('region', { name: '선택한 관계 기록' })
        expect(pinned.textContent).not.toContain('Explains relation evidence')
        expect(within(pinned).getByText('관계를 기록한 당시 두 문장을 확인할 수 없습니다.')).toBeTruthy()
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
      await history.findByText('관계 기록 r12의 날짜를 확인할 수 없습니다.')
      expect(history.queryByLabelText('리비전 12')).toBeNull()
    } finally {
      releasePeriod()
    }
  })

  it('renders World relation/conflict graph from additive edges and structured Before/After diff cards', async () => {
    let sourceIsPublic = true
    const log = fakeWorldLog([
      addedEdge({ seq: 12, at: '2026-11-01T14:12:36Z', fromFactId: 'wf-2',
        endpoints: { toFactId: 'wf-1', fromClaim: 'Synthesized multi-node memory visualization contract',
          toClaim: 'Use strict OKLCH tokens across Dashboard CSS' } }),
      claimChange({
        seq: 16, at: '2026-12-02T07:00:00Z', kind: 'ADDED', actor: 'ocaml-dev',
        claimId: 'wf-2', claim: 'Synthesized multi-node memory visualization contract',
      }),
      claimChange({
        seq: 17, at: '2026-12-02T08:00:00Z', actor: 'atlas', summary: 'Hardened OKLCH SSOT constraint',
        claimId: 'wf-1', claim: 'Use strict OKLCH tokens across Dashboard CSS', previousClaim: 'Raw hex permitted',
      }),
    ])
    serveWorld(() => ({
      log: { __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: log.observedRev },
      claims: [
        {
          claimId: 'wf-1',
          claim: 'Use strict OKLCH tokens across Dashboard CSS',
          supportingKeepers: ['atlas'],
          category: 'constraint',
          facets: ['css'],
          revision: 3,
        },
        {
          claimId: 'wf-2',
          claim: 'Synthesized multi-node memory visualization contract',
          stage: 'CONSOLIDATED' as const,
          supportingKeepers: ['atlas', 'ocaml-dev'],
          category: 'validated_approach',
          facets: ['graph'],
          revision: 4,
        },
      ].filter(({ claimId }) => sourceIsPublic || claimId !== 'wf-1'),
      edges: sourceIsPublic ? [
        {
          fromFactId: 'wf-2',
          toFactId: 'wf-1',
          kind: 'REFINES',
          reason: 'Derived UI spec from OKLCH policy',
          createdSeq: 12,
        },
      ] : [],
    }), log)

    await renderDive(container)

    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-tab-chronology"]')?.getAttribute('aria-selected')).toBe('true')
      expect(container.querySelector('[data-testid="world-memory-chronology"]')?.textContent).toContain('Use strict OKLCH tokens')
    })
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-browse"]')!)
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="world-memory-categories"]')?.textContent).toContain('Use strict OKLCH tokens')
    })
    const openConstraint = container.querySelector<HTMLButtonElement>(
      '[data-testid="world-memory-categories"] button[aria-label*="Use strict OKLCH tokens"]',
    )!
    fireEvent.click(openConstraint)
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[data-testid="mg-node"]')).toHaveLength(2)
      expect(container.querySelectorAll('[data-testid="mg-edge"]')).toHaveLength(1)
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('wf-1')
    })

    // Switching views keeps the selected claim, while selecting the end of a relation changes it.
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-matrix"]')!)
    const matrix = () => container.querySelector('[data-testid="world-memory-relation-matrix"]')
    await vi.waitFor(() => expect(matrix()?.querySelector('.wm-matrix-tally:not(.is-empty)')).not.toBeNull())
    fireEvent.click(matrix()!.querySelector<HTMLButtonElement>('.wm-matrix-tally:not(.is-empty)')!)
    await vi.waitFor(() => {
      expect(matrix()?.querySelector('[aria-label^="출처 기억"]')?.getAttribute('aria-pressed')).toBe('true')
    })
    fireEvent.click(matrix()!.querySelector<HTMLButtonElement>('[aria-label^="결과 기억"]')!)
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!)
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('wf-2')
    })
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-chronology"]')!)
    await vi.waitFor(() => {
      expect(container.querySelector('.wc-entry[aria-current="true"]')?.textContent).toContain('Synthesized multi-node')
    })

    // Switch to Temporal Diff -> Updated and verify structured Before/After card
    const diffTab = [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')]
      .find((b) => b.textContent?.includes('바뀐 기억'))!
    fireEvent.click(diffTab)
    await vi.waitFor(() => expect(container.querySelector('[aria-label="시간별 기억 변화"]')).not.toBeNull())

    const updatedBtn = [...container.querySelectorAll<HTMLButtonElement>('[aria-label="변경 유형"] button')]
      .find((b) => b.textContent?.includes('수정'))!
    fireEvent.click(updatedBtn)
    await vi.waitFor(() => expect(container.querySelector('[data-testid="memory-diff-entry"]')).not.toBeNull())

    const entry = container.querySelector('[data-testid="memory-diff-entry"]')!
    expect(entry.textContent).toContain('Raw hex permitted')
    expect(entry.textContent).toContain('Use strict OKLCH tokens across Dashboard CSS')
    expect(entry.textContent).toContain('변경 전')
    expect(entry.textContent).toContain('변경 후')

    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!)
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="mg-inspector"]')?.textContent).toContain('wf-2')
    })
    const openComparison = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '두 Keeper 비교')!
    fireEvent.click(openComparison)
    const comparison = () => container.querySelector('section[aria-label="두 Keeper 비교"]')
    await vi.waitFor(() => expect(comparison()).not.toBeNull())
    const choose = (index: number, value: string) => {
      const select = comparison()!.querySelectorAll<HTMLSelectElement>('select')[index]!
      select.value = value
      fireEvent.change(select)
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
    fireEvent.click(relations)
    await vi.waitFor(() => {
      expect(comparison()!.querySelector('[aria-label="출처에서 결과로 구체화"]')).not.toBeNull()
      expect(comparison()!.querySelector('.wk-comparison-reason')?.textContent).toContain('Derived UI spec from OKLCH policy')
    })
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-chronology"]')!)
    await vi.waitFor(() => expect(comparison()).toBeNull())
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!)
    await vi.waitFor(() => {
      const keepers = Array.from(comparison()?.querySelectorAll('select') ?? [], (select) => select.value)
      expect(keepers).toEqual(['atlas', 'ocaml-dev'])
      expect(comparison()?.querySelector('.wk-comparison-reason')?.textContent).toContain('Derived UI spec from OKLCH policy')
    })
    const endpoints = comparison()!.querySelectorAll<HTMLButtonElement>('.wk-comparison-claim')
    expect(endpoints[0]?.textContent).toContain('Use strict OKLCH tokens')
    expect(endpoints[1]?.textContent).toContain('Synthesized multi-node')
    fireEvent.click(endpoints[0]!)
    await vi.waitFor(() => {
      const inspector = container.querySelector('[data-testid="mg-inspector"]')
      expect(inspector?.textContent).toContain('wf-1')
      expect(document.activeElement).toBe(inspector?.querySelector('.mg-inspector-claim'))
      expect(endpoints[0]?.getAttribute('aria-current')).toBe('true')
      expect(endpoints[1]?.getAttribute('aria-current')).toBeNull()
    })

    const revisionLink = [...comparison()!.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.includes('관계 기록 r12 보기'))!
    await act(async () => { fireEvent.click(revisionLink) })
    await vi.waitFor(() => {
      const record = container.querySelector('[aria-label="선택한 관계 기록"]')
      expect(record?.querySelector('time')?.getAttribute('datetime')).toBe('2026-11-01T14:12:36.000Z')
      expect(record?.textContent).toContain('Derived UI spec from OKLCH policy')
      expect(record?.textContent).toContain('Synthesized multi-node memory visualization contract')
      expect(record?.textContent).toContain('Use strict OKLCH tokens across Dashboard CSS')
    })
    expect(log.askedChanges()).toEqual([12])
    expect(container.querySelector('[data-testid="mg-tab-chronology"]')?.getAttribute('aria-selected')).toBe('true')
    expect(document.activeElement).toBe(container.querySelector('[data-testid="mg-tab-chronology"]'))
    expect(timeWindow.peek()).toBe('24h')

    sourceIsPublic = false
    await reconnectMemoryTab()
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
        claimId: 'wf-shared', claim: 'Shared integration', category: 'validated_approach',
        supportingKeepers: ['atlas', 'beta'], facets: ['architecture'],
      },
      {
        claimId: 'wf-source', claim: 'Public foundation', category: 'world_state',
        supportingKeepers: ['atlas'], facets: ['architecture'],
      },
      { claimId: 'wf-atlas', claim: 'Atlas-only claim', category: 'constraint', supportingKeepers: ['atlas'], facets: ['policy'] },
      { claimId: 'wf-beta', claim: 'Beta-only claim', category: 'fact', supportingKeepers: ['beta'], facets: [] },
      { claimId: 'wf-unrelated', claim: 'Unrelated claim', category: 'lesson_learned', supportingKeepers: ['gamma'], facets: [] },
    ]
    let snapshotClaims = claims
    const request = serveWorld(() => ({
      claims: snapshotClaims, edges: [{ fromFactId: 'wf-shared', toFactId: 'wf-source', kind: 'REFINES' }],
    }), fakeWorldLog())

    const scopeControl = (id: string) => container.querySelector<HTMLElement>(`[data-testid="world-scope-${id}"]`)
    const selectScope = async (panel: string, label: string) => {
      const labelKey = (value: string) => value.toLowerCase().replace(/[\s_-]/g, '')
      const findChoice = () => [...(scopeControl(`${panel}-choices`)?.querySelectorAll<HTMLButtonElement>('button[aria-pressed]') ?? [])]
        .find((button) => labelKey(button.textContent ?? '').includes(labelKey(label)))
      await vi.waitFor(() => expect(findChoice()).toBeDefined())
      fireEvent.click(findChoice()!)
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
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-categories"]')!)
    await vi.waitFor(() => expect(scopeControl('keepers')).not.toBeNull())
    fireEvent.click(scopeControl('keepers')!)
    await selectScope('keepers', 'atlas')
    await selectScope('keepers', 'beta')
    await vi.waitFor(() => checkGraph(['Shared integration', 'Public foundation', 'Atlas-only claim', 'Beta-only claim']))
    fireEvent.click(scopeControl('common')!)
    await vi.waitFor(() => {
      checkGraph(['Shared integration', 'Public foundation'])
      expect(matchCounts()).toEqual(['1', '1'])
      expect(container.querySelectorAll('[data-testid="world-mg-shell"] [data-testid="mg-edge"]')).toHaveLength(1)
    })

    fireEvent.click(scopeControl('reset')!)
    fireEvent.click(scopeControl('categories')!)
    await selectScope('categories', 'constraint')
    await selectScope('categories', 'validated approach')
    await vi.waitFor(() => {
      checkGraph(['Shared integration', 'Public foundation', 'Atlas-only claim'])
      expect(matchCounts()).toEqual(['2', '1'])
    })

    fireEvent.click(scopeControl('reset')!)
    fireEvent.click(scopeControl('bundles')!)
    await selectScope('bundles', 'Public foundation')
    await selectScope('bundles', 'Atlas-only claim')
    await vi.waitFor(() => {
      checkGraph(['Shared integration', 'Public foundation', 'Atlas-only claim'])
      expect(matchCounts()).toEqual(['3', '0'])
    })

    const sharedNode = graphNodes().find((node) => node.getAttribute('aria-label')?.includes('Shared integration'))!
    fireEvent.click(sharedNode)
    await vi.waitFor(() => expect(scopeControl('pin')).not.toBeNull())
    fireEvent.click(scopeControl('pin')!)
    await vi.waitFor(() => expect(scopeControl('pins')).not.toBeNull())
    fireEvent.click(scopeControl('pins')!)
    await vi.waitFor(() => {
      checkGraph(['Shared integration', 'Public foundation'])
      expect(matchCounts()).toEqual(['1', '1'])
    })

    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="mg-tab-tree"]')!)
    const treeRows = () => [...container.querySelectorAll('[data-testid="mg-tree-pane"] .mg-tree-item')]
    const treeRow = (claim: string) => treeRows().find((node) => node.querySelector('p')?.textContent === claim)
    await vi.waitFor(() => {
      expect(treeRows()).toHaveLength(2)
      expect(treeRow('Shared integration')?.textContent).toContain('직접 일치')
      expect(treeRow('Public foundation')?.textContent).toContain('연결된 기억')
    })

    fireEvent.click(scopeControl('reset')!)
    await selectScope('bundles', 'Atlas-only claim')
    await vi.waitFor(() => {
      expect(treeRows()).toHaveLength(1)
      expect(treeRow('Atlas-only claim')).toBeDefined()
    })
    snapshotClaims = claims.filter((claim) => claim.claimId !== 'wf-atlas')
    await reconnectMemoryTab()
    await vi.waitFor(() => {
      expect(scopeControl('match-count')).toBeNull()
      expect(treeRows()).toHaveLength(snapshotClaims.length)
      expect(treeRow('Atlas-only claim')).toBeUndefined()
      expect(treeRow('Unrelated claim')).toBeDefined()
    })
    expect(new Set(request.mock.calls.map(([input, init]) => graphqlOperation(input, init) ?? pathname(input))))
      .toEqual(new Set(['MemoryTabWorldMemoryQuery', 'WorldMemoryDiffReadsQuery', CURATOR_PATH]))
  })

  it.each([
    { apart: 'within minutes', bar: 'a minute',
      at: ['2026-12-01T09:10:05Z', '2026-12-01T09:10:50Z', '2026-12-01T09:12:10Z'] },
    { apart: 'over days', bar: 'six hours',
      at: ['2026-11-27T06:30:00Z', '2026-11-27T11:50:00Z', '2026-12-01T13:00:00Z'] },
  ])('puts World changes that came $apart into bars of $bar', async ({ at: [first, second, last] }) => {
    serveWorld(() => ({ claims: [
      { claimId: 'wf-1', claim: 'Claim A', supportingKeepers: ['atlas'], category: 'constraint' },
    ] }), fakeWorldLog([
      claimChange({ seq: 1, at: first!, kind: 'ADDED', claimId: 'wf-1', claim: 'Claim A' }),
      claimChange({ seq: 2, at: second!, kind: 'ADDED', claimId: 'wf-2', claim: 'Claim B' }),
      claimChange({ seq: 3, at: last!, kind: 'RETRACTED', claimId: 'wf-2', claim: 'Claim B' }),
    ], '2026-12-02T08:00:00Z'))
    await pickPeriod('7d')

    await renderDive(container)
    fireEvent.click(await within(container).findByTestId('mg-tab-categories'))
    await vi.waitFor(() => expect(container.querySelector('.u-over')).not.toBeNull())
    const over = container.querySelector<HTMLElement>('.u-over')!
    const width = Number.parseFloat(over.style.width) || 400
    vi.spyOn(over, 'getBoundingClientRect').mockReturnValue({
      left: 0, top: 0, right: width, bottom: 160, width, height: 160, x: 0, y: 0, toJSON() { return {} },
    })

    // The legend reads the last bar until the pointer is on the first one.
    const readings = () => [...container.querySelectorAll('.uplot-host .u-legend .u-value')].slice(1).map((value) => value.textContent)
    expect(readings()).toEqual(['0', '-1'])
    over.dispatchEvent(new MouseEvent('mouseenter', { clientX: 1, clientY: 20, bubbles: true }))
    over.dispatchEvent(new MouseEvent('mousemove', { clientX: 1, clientY: 20, bubbles: true }))
    expect(readings()).toEqual(['2', '0'])
  })

  it.each([
    { endTotal: null, retrievalHeat: null, heat: '기록을 다 읽지 못함', undated: true },
    { endTotal: 2, retrievalHeat: { hot: 4, warm: 3, cold: 2, neverRetrieved: 1, totalEvents: 16 }, heat: '4/3/2/1', undated: false },
  ])('counts the World flow back from the end count $endTotal, and a brush over its bars filters the Temporal Diff', async ({
    endTotal, retrievalHeat, heat, undated,
  }) => {
    const middle = claimChange({ seq: 2, at: '2026-12-01T10:20:00Z', kind: 'ADDED', claimId: 'wf-10', claim: 'Item at 10:20' })
    const third = claimChange({ seq: 3, at: '2026-12-01T11:45:00Z', kind: 'ADDED', claimId: 'wf-11', claim: 'Third item' })
    const log = fakeWorldLog([
      claimChange({ seq: 1, at: '2026-12-01T09:10:00Z', kind: 'ADDED', claimId: 'wf-09', claim: 'Item at 09:10' }),
      middle,
      third,
      claimChange({ seq: 4, at: '2026-12-01T11:50:00Z', kind: 'RETRACTED', claimId: 'wf-08', claim: 'Item withdrawn at 11:50' }),
    ], '2026-12-02T08:00:00Z')
    log.endTotal = endTotal
    log.retrievalHeat = retrievalHeat
    // Exercise a nullable wire date without changing the log's period selection.
    if (undated) log.recordedAt = change => change.seq === third.seq ? null : change.recordedAt
    serveWorld(() => ({ claims: [
      { claimId: 'wf-1', claim: 'Claim A', supportingKeepers: ['atlas'], category: 'constraint' },
      { claimId: 'wf-2', claim: 'Claim B', stage: 'CONSOLIDATED', supportingKeepers: ['atlas'], category: 'fact' },
    ] }), log)

    await renderDive(container)

    await vi.waitFor(() => expect(container.querySelector('[data-testid="world-mg-shell"]')).not.toBeNull())
    fireEvent.click(within(container).getByTestId('mg-tab-categories'))
    await vi.waitFor(() => expect(container.querySelector('.u-over')).not.toBeNull())

    const chart = container.querySelector('.uplot-host')!
    expect(chart.querySelector('.u-legend')?.textContent?.includes('전체')).toBe(endTotal !== null)
    expect(chart.textContent?.includes('증감만 표시합니다')).toBe(endTotal === null)

    // Open Temporal Diff tab (Added subtab active by default)
    const diffTab = [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')]
      .find((b) => b.textContent?.includes('바뀐 기억'))!
    fireEvent.click(diffTab)
    const entries = () => [...container.querySelectorAll<HTMLDetailsElement>('[data-testid="memory-diff-entry"]')]
    await vi.waitFor(() => expect(entries()).toHaveLength(3))
    const entryFor = (claim: string) => entries().find(entry => within(entry).queryByText(claim, { selector: 'p' }))!
    const selected = entryFor(middle.claim)
    const last = entryFor(third.claim)
    expect(last.querySelector('time') === null).toBe(undated)
    last.open = true
    expect(container.querySelector('.wm-totals')?.textContent).toContain(heat)

    const over = container.querySelector<HTMLElement>('.u-over')!
    const width = Number.parseFloat(over.style.width) || 400
    vi.spyOn(over, 'getBoundingClientRect').mockReturnValue({
      left: 0, top: 0, right: width, bottom: 160, width, height: 160, x: 0, y: 0, toJSON() { return {} },
    })

    // The legend reads the last bar until the pointer is on an earlier one.
    const readings = () => [...chart.querySelectorAll('.u-legend .u-value')].slice(1).map((value) => value.textContent)
    expect(readings()).toEqual(endTotal === null ? ['0', '-1'] : ['1', '-1', '2'])
    over.dispatchEvent(new MouseEvent('mouseenter', { clientX: 1, clientY: 20, bubbles: true }))
    over.dispatchEvent(new MouseEvent('mousemove', { clientX: 1, clientY: 20, bubbles: true }))
    expect(readings()).toEqual(endTotal === null ? ['1', '0'] : ['1', '0', '1'])

    const dragFraction = (startFrac: number, endFrac: number) => {
      const x1 = Math.round(width * startFrac)
      const x2 = Math.round(width * endFrac)
      over.dispatchEvent(new MouseEvent('mouseenter', { clientX: x1, clientY: 20, bubbles: true }))
      over.dispatchEvent(new MouseEvent('mousedown', { button: 0, clientX: x1, clientY: 20, bubbles: true }))
      over.dispatchEvent(new MouseEvent('mousemove', { clientX: x2, clientY: 20, movementX: x2 - x1, movementY: 0, bubbles: true }))
      document.dispatchEvent(new MouseEvent('mouseup', { button: 0, clientX: x2, clientY: 20, bubbles: true }))
    }

    // A full-width selection keeps all three additions even when one has no bar.
    act(() => dragFraction(0, 1))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="uplot-brush-active"]')).not.toBeNull())
    expect(entries()).toHaveLength(3)
    // Unfiltered World Graph MUST NOT show '차트 시간 범위 필터 적용 중' banner
    expect(container.querySelector('[data-testid="world-mg-shell"] [data-testid="mg-brush-banner"]')).toBeNull()

    // A narrow selection keeps the middle bar and any change the chart cannot place.
    act(() => dragFraction(0.42, 0.58))
    await vi.waitFor(() => expect(entries()).toHaveLength(undated ? 2 : 1))
    expect(selected.isConnected).toBe(true)
    expect(last.isConnected).toBe(undated)
    if (undated) expect(last.open).toBe(true)
    expect(container.querySelector('[data-testid="world-mg-shell"] [data-testid="mg-brush-banner"]')).toBeNull()
    fireEvent.click(within(container).getByRole('button', { name: '필터 해제' }))
    await vi.waitFor(() => expect(entries()).toHaveLength(3))
    expect(log.faults).toEqual([])
  })
})
