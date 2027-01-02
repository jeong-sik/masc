import { toolReceipt } from '../../test-support/keeper-decision'
import { act, cleanup, fireEvent, render, renderHook, waitFor, within } from '@testing-library/react'
import { flushSync } from 'react-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
  parseKeepersGqlVariables,
} from '../../test-support/keepers-graphql'
import { OBSERVER_INSTANCE_HEADER } from '../../lib/observer-protocol'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { answerReceipt } from '../../test-support/keeper-answer'
import * as changes from '../../test-support/connector-change-wire'
import { html } from '../../lib/html'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { observedLoading, observedValue, resourceCache } from '../../core/resource-cache'
import { releaseAllViewStreams } from '../../core/view-stream-slot'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import { connectorTimelinePath, keeperSlackBotPath } from '../../routes/paths'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import { chatFrame, chatResponse, runFinished, runStarted } from '../../test-support/keeper-run-frames'
import { makeExample } from '../../test-support/model-settings'
import { renderInShell } from '../../test-support/relay-shell'
import { RoutedScreen } from '../../test-support/routed-screen'
import { toolCallsRead, toolCallsReply, type ToolCallsRead } from '../../test-support/tool-calls-graphql'
import { recentRange, timelinePreferenceKey } from './connector-timeline-preferences'
import { toolText, turnText } from './connector-ask-followup'
import { decodeSelections } from './connector-recorded-answers'
import { useTimelineDecisions } from './connector-decision-read'
import { connectorTimeline } from './connector-timeline-entry'
import { activityScope, webhookScope } from './connector-timeline-scope'
import { KeepersWorkspace } from './index'
import { loadKeeperRosterSource, readKeeperRosterSources } from './keeper-roster-read'
import { readKeeperIdentityConnections, type IdentityConnection } from './keeper-identity-connections'

vi.mock(import('./keeper-identity-connections'), async original => ({
  ...(await original()),
  readKeeperIdentityConnections: vi.fn(),
  useKeeperIdentityConnections: vi.fn(),
  loadKeeperIdentityConnections: vi.fn(),
}))

const github: IdentityConnection = { providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }
const notion: IdentityConnection = { providerId: 'notion', providerLabel: 'Notion', state: { kind: 'off' } }
const records = connectorTimelinePath({ kind: 'records' })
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
  return html`<${RoutedScreen} screen=${KeepersWorkspace} subroute=${r.subroute} entityId=${r.entityId}
    entityTab=${r.entityTab} onNavigate=${resetRouterForTests} onInspect=${vi.fn()} />`
}

const activityPage = (entries: unknown[], next: string | null = null) =>
  Response.json({ schema: 'masc.external_activity.v1', entries, next })
const incoming = {
  id: 'a'.repeat(64), ts: 350, keeper: 'unattached', service: 'slack', kind: 'message',
  state: 'received', label: 'product-reviews', installation: null, http_status: null,
}
const hook = {
  id: 'b'.repeat(64), ts: 250, keeper: null, service: 'webhook', kind: 'webhook_out',
  state: 'confirmed', label: 'deployed', installation: 'builds', http_status: 202,
}

const gateSnapshot = (queue: unknown[] = [], resolved: unknown[] = []) => ({
  identity_operations: [], approval_queue: queue.map(item =>
    item && typeof item === 'object' ? { decision_route: 'DASHBOARD_GATE', waits_for_person: true, ...item } : item),
  recent_resolved: resolved,
  recent_resolved_page: {
    returned: resolved.length, matched: resolved.length, limit: 20, window_minutes: 1440,
    truncated: false, scan_exhausted: false,
  },
})
const askNode = (row: { keeperName: string; askId: string }) => `${row.keeperName}/${row.askId}`
const asksResponse = <Row extends { keeperName: string; askId: string }>(...asks: readonly Row[]) => Response.json({ data: { keeperAsks: {
  __typename: 'KeeperAsksList', returned: asks.length, olderByKeeper: [], asks: asks.map(row => ({ ...row, id: askNode(row) })),
} } })
const question = {
  questionId: 'q1', header: '여행 경로', prompt: '첫 목적지는 어디인가요?', mode: 'SINGLE',
  freeText: { allowed: true, hint: null },
  choices: [{ choiceId: 'c1', label: '인천', description: '해안 쪽' }, { choiceId: 'c2', label: '서울', description: null }],
}
const ask = {
  askId: 'ask01', keeperName: 'unattached', viewerCanAnswer: true, context: '주말 여행', taskId: null, goalId: null, askedAt: 400,
  returnsTo: 'SLACK_CONVERSATION' as const,
  questions: [question], resolution: { __typename: 'KeeperAskOpen', open: true },
}
function archivedQuestions(requests: (number | null)[]) {
  return (url: URL) => {
    if (url.searchParams.get('operationName') !== 'ConnectorQuestionsQuery') return
    const { resolvedWithinMinutes } = JSON.parse(url.searchParams.get('variables')!)
    requests.push(resolvedWithinMinutes)
    const keepers = ['studio', 'art']
    if (resolvedWithinMinutes === null) return asksResponse(...keepers.map(keeperName => ({
      ...ask, keeperName, taskId: 'team:42', askId: 'old-' + keeperName,
      resolution: { __typename: 'KeeperAskWithdrawn', reason: keeperName + ' 일정 취소', withdrawnAt: 500 },
    })))
    return Response.json({ data: { keeperAsks: {
      __typename: 'KeeperAsksList', returned: 0, asks: [],
      olderByKeeper: keepers.map(keeperName => ({ keeperName, count: 1 })),
    } } })
  }
}
function network(options: {
  extra?: (url: URL, init?: RequestInit) => Response | Promise<Response> | undefined
  githubInput?: Record<string, unknown>
  githubTask?: string
  truncated?: boolean; full?: boolean; roster?: typeof keepers; hold?: Promise<void>
  activity?: (url: URL) => Response | Promise<Response>
  catalog?: (url: URL) => Response | Promise<Response>
  patchbay?: () => Response | Promise<Response>
  beforeRead?: (path: string, signal: AbortSignal | null | undefined, calls: ToolCallsRead | null) => Promise<void>
} = {}) {
  const calls: string[] = []
  const limits: number[] = []
  const originals: string[] = []
  const periods: string[] = []
  const instance = { id: 'one' }
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
    const { pathname } = url
    if (options.beforeRead) {
      await options.beforeRead(pathname, init?.signal ?? (input instanceof Request ? input.signal : null), toolCallsRead(input, init))
    }
    const provided = options.extra?.(url, init)
    if (provided) return provided
    const operation = url.searchParams.get('operationName')
    if (operation === 'ConnectorQuestionsQuery') return asksResponse()
    if (operation === 'KeeperToolApprovalsQuery') return Response.json({ data: { keeperToolApprovals: [] } })
    if (operation === 'PersonalKeepersWireListQuery') return Response.json({ data: { personalKeepers: [] } })
    if (pathname === '/api/v1/external-activity/gate' || pathname === '/api/v1/external-activity/mine/gate') return Response.json(gateSnapshot())
    if (pathname === '/api/v1/external-activity/decisions' || pathname === '/api/v1/external-activity/mine/decisions') {
      return Response.json({ schema: 'masc.tool_decisions.v1', entries: [], next: null })
    }
    if (pathname === '/api/v1/connector-inputs') return Response.json({ pending: [] })
    if (pathname === '/api/v1/external-activity/mine') return activityPage([])
    if (pathname === '/graphql' && url.searchParams.get('operationName') === 'ConnectorPatchActivityQuery') {
      return options.patchbay?.() ?? Response.json({ data: { patchbay: {
        refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 }, patches: [],
      } } })
    }
    if (pathname === '/api/v1/external-activity') return options.activity?.(url) ?? activityPage([])
    if (pathname === '/api/v1/keepers/oauth/attached-tools') return options.catalog?.(url) ?? Response.json({ keeper: url.searchParams.get('keeper'), providers: [] })
    const rawUrl = input instanceof Request ? input.url : String(input)
    if (isKeepersRosterGqlUrl(rawUrl, init)) {
      const vars = parseKeepersGqlVariables(rawUrl, init)
      const name = typeof vars.name === 'string' ? vars.name : null
      const roster = options.roster ?? keepers
      return Response.json(makeKeepersRosterGqlEnvelope({
        keepers: name ? roster.filter(row => row.name === name) : roster,
        observer_instance_id: instance.id,
        total: name ? 1 : roster.length + Number(!!options.truncated),
        truncated: !name && options.truncated === true,
      }))
    }
    if (isKeepersTurnsGqlUrl(rawUrl, init)) {
      return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [], observer_instance_id: instance.id }))
    }
    const read = toolCallsRead(input, init)
    if (read) {
      calls.push(read.keeper)
      limits.push(read.limit)
      if (options.hold) await options.hold
      if (read.keeper === 'offline') return Response.json({ error: 'unavailable' }, { status: 503 })
      const shared = { tool: 'github_get_pr_info', executionId: 'shared', durationMs: 15, output: 'clipped preview' }
      if (read.kind === 'between') {
        // A period read answers only the period's rows and says whether it cut any.
        periods.push(`${read.keeper}:${read.from}-${read.until}`)
        return toolCallsReply(read, { calls: [{ ...shared, ts: read.from + 1 }] })
      }
      if (read.kind === 'turn') return Response.json({ data: { keeperTurnToolCalls: null } })
      return toolCallsReply(read, { calls: [
        { ...shared, ts: read.keeper === 'studio' ? 300 : 100, input: options.githubInput, taskId: options.githubTask ?? null },
        { tool: 'notion_misc', ts: 200, outcome: 'FAILED', output: 'lookup error' },
        { tool: 'notgithub_fake', ts: 201, output: 'unrelated' },
        ...(options.full ? Array.from({ length: 47 }, () => ({ recordKind: 'LIFECYCLE_EVENT' } as const)) : []),
      ] })
    }
    const keeper = pathname.split('/').at(-2)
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
  return { calls, originals, instance, limits, periods }
}

// Load the route during test collection. A cold module transform belongs
// outside the wait for the first row. Data reads still start on mount.
await connectorTimeline.preload()

describe('Keeper workspace connector timeline', () => {
  beforeEach(() => {
    window.localStorage.clear()
    resetAuthStateForTests()
    observer.resetObserverStateForTests()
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
    observer.resetObserverStateForTests()
    resetAuthStateForTests()
    resetRouterForTests()
  })

  const summaryAnswer = (url: URL) => {
    if (!url.pathname.endsWith('/activity-summary')) return undefined
    const keeper = url.pathname.split('/').at(-2)!
    const calls = keeper === 'studio' ? 1 : 0
    return Response.json({ keeper, from: Number(url.searchParams.get('from')), until: Number(url.searchParams.get('until')),
      calls, calls_outside_turns: calls, truncated: false, ledger_from: 0,
      counted_from: Number(url.searchParams.get('from')), turns: [], attention: [] })
  }

  it('asks for the requested period of failed connector calls and opens the exact turn beyond that period', async () => {
    const reads: object[] = []
    let start = 0
    let end = 0
    network({ extra: (url, init) => {
      const { pathname, searchParams: params } = url
      if (pathname.endsWith('/activity-summary')) {
        if (!pathname.endsWith('/studio/activity-summary')) return summaryAnswer(url)
        start = Number(params.get('from'))
        end = Number(params.get('until'))
        return Response.json({ keeper: 'studio', from: start, until: end, calls: 2, calls_outside_turns: 0,
          truncated: true, ledger_from: 0, counted_from: start + 60, turns: [],
          attention: [{ kind: 'failed_calls', failure_class: null, calls: 1 }] })
      }
      const read = toolCallsRead(url, init)
      if (read?.kind !== 'failures' && read?.kind !== 'turn') return
      reads.push(read)
      const call = { tool: 'github_get_pr_info', ts: start, turnRef: 'trace#studio#4', outcome: 'FAILED', durationMs: 5004 } as const
      return read.kind === 'failures' ? toolCallsReply(read, { calls: [call] })
        : toolCallsReply(read, { from: start - 2, until: end, calls: [{ ...call, ts: start - 1, outcome: 'SUCCEEDED' }, call] })
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    fireEvent.click(view.getByRole('button', { name: '요약' }))
    fireEvent.click(await view.findByRole('button', { name: 'studio 이 기간의 커넥터 실패' }))
    const show = await view.findByRole('button', { name: '같은 턴의 호출 보기' })
    const failures = { kind: 'failures', keeper: 'studio', from: start, until: end }
    expect(reads).toMatchObject([failures])
    fireEvent.click(show)
    await waitFor(() => expect(view.container.querySelector('.ct-turn-head')).not.toBeNull())
    expect(reads).toMatchObject([failures, { kind: 'turn', keeper: 'studio', turnRef: 'trace#studio#4' }])
    fireEvent.click(view.getByRole('button', { name: '기간의 실패 목록으로' }))
    await view.findByRole('button', { name: '같은 턴의 호출 보기' })
    expect(reads.at(-1)).toMatchObject(failures)
    fireEvent.click(view.getByRole('button', { name: /커넥터 실패 .*필터 해제/ }))
    await view.findByText('#1 · studio revision')
  })

  it.each(['empty', 'partial', 'unavailable'])(
    'separates an empty failure period from an unconfirmed read (%s)', async mode => {
      network({ extra: (url, init) => {
        const { pathname, searchParams: p } = url
        const from = Number(p.get('from'))
        const until = Number(p.get('until'))
        if (pathname.endsWith('/studio/activity-summary')) return Response.json({
          keeper: 'studio', from, until, calls: 1, calls_outside_turns: 1, truncated: true,
          ledger_from: 0, counted_from: from + 60, turns: [], attention: [],
        })
        const read = toolCallsRead(url, init)
        if (read?.kind !== 'failures') return summaryAnswer(url)
        if (mode === 'unavailable') return Response.json({}, { status: 403 })
        return toolCallsReply(read, { ledgerFrom: mode === 'partial' ? read.from + 1 : 0 })
      } })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await view.findByText('#1 · studio revision')
      fireEvent.click(view.getByRole('button', { name: '요약' }))
      fireEvent.click(await view.findByRole('button', { name: 'studio 이 기간의 커넥터 실패' }))
      await view.findByText(mode === 'empty' ? /이 기간에 보관된 기록에서/ : /조회가 불완전합니다/)
      expect(view.queryByText(/이 기간에 보관된 기록에서/) !== null).toBe(mode === 'empty')
    })

  it('narrows the timeline to the Keeper and period a summary names', async () => {
    const { periods } = network({ extra: summaryAnswer })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    fireEvent.click(view.getByRole('button', { name: '요약' }))
    const studio = await view.findByRole('button', { name: 'studio' })
    expect(studio.closest('.as-keeper')).not.toBeNull()
    fireEvent.click(studio)
    const period = await view.findByRole('button', { name: /~ .+ 필터 해제$/ })
    expect(view.getByRole('button', { name: 'studio 필터 해제' })).toBeTruthy()
    // The newest rows are stamped in 1970; the summary counted the last hour.
    // The period's own row comes from a period read, not from those rows.
    await waitFor(() => expect(periods.some(read => read.startsWith('studio:'))).toBe(true))
    const [from, until] = periods.find(read => read.startsWith('studio:'))!.slice('studio:'.length).split('-').map(Number)
    expect(until! - from!).toBe(3600)
    expect(await view.findByText('#1 · studio revision')).toBeTruthy()
    fireEvent.click(period)
    expect(await view.findByText('#1 · studio revision')).toBeTruthy()
  })

  it('reads the accounts that answer next again when the model settings change, for an administrator alone', async () => {
    const listeners = new Set<(frame: observer.ObserverFrame) => void>()
    const frames = vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    const change = () => act(async () => {
      const data = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'runtime_resolved' }
      for (const listener of [...listeners]) listener({ id: '1', event: data.type, data, raw: JSON.stringify(data) })
    })
    let reads = 0
    network({ extra: (url) => {
      if (url.searchParams.get('operationName') !== 'modelsScreenQuery') return undefined
      reads += 1
      return Response.json({ data: { modelSettings: makeExample() } })
    } })
    resetRelayEnvironmentForTest()
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    await waitFor(() => expect(reads).toBe(1))
    await change()
    await waitFor(() => expect(reads).toBe(2), { timeout: 3000 })

    act(() => { authSession.value = makeSignedInSession({ role: 'worker' }) })
    await change()
    await new Promise((resolve) => setTimeout(resolve, 700))
    expect(reads).toBe(2)
    frames.mockRestore()
  })

  it('lets a summary period replace the day and hour picks, and a later pick replace the period', async () => {
    window.localStorage.setItem(timelinePreferenceKey(authSession.value)!, JSON.stringify({
      compact: false, webhooks: 'hidden', filters: { from: '2026-01-01', to: '2026-01-02', hour: 3 },
    }))
    network({ extra: summaryAnswer })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByRole('button', { name: /^03:00.* 필터 해제$/ })
    fireEvent.click(view.getByRole('button', { name: '요약' }))
    fireEvent.click(await view.findByRole('button', { name: 'studio' }))
    const period = { name: /~ .+ 필터 해제$/ }
    await view.findByRole('button', period)
    expect(view.queryByRole('button', { name: /^2026-01-01 – 2026-01-02 필터 해제$/ })).toBeNull()
    expect(view.queryByRole('button', { name: /^03:00.* 필터 해제$/ })).toBeNull()
    const dates = view.getByRole('button', { name: /^기간/ })
    // The picker counts the period with the day and hour picks.
    expect(dates.textContent).toMatch(/기간\s*1/)
    fireEvent.click(dates)
    fireEvent.click(view.getByRole('button', { name: '최근 30일' }))
    expect(view.queryByRole('button', period)).toBeNull()
    // The summary stays open after a hand-off.
    fireEvent.click(view.getByRole('button', { name: 'studio' }))
    await view.findByRole('button', period)
    fireEvent.click(view.getByRole('button', { name: /^기간/ }))
    fireEvent.click(view.getByRole('button', { name: '전체' }))
    expect(view.queryByRole('button', period)).toBeNull()
  })

  it('keeps old open questions and requests earlier closures only on demand, inside the mounted roster', async () => {
    const requests: (number | null)[] = []
    const closed = { ...ask, askId: 'old01', context: '이전 요청', askedAt: 1, taskId: 'team:42',
      resolution: { __typename: 'KeeperAskWithdrawn', reason: '이전 요청 취소', withdrawnAt: 2 } }
    network({ extra: url => {
      if (url.searchParams.get('operationName') !== 'ConnectorQuestionsQuery') return
      const { resolvedWithinMinutes } = JSON.parse(url.searchParams.get('variables')!)
      requests.push(resolvedWithinMinutes)
      if (resolvedWithinMinutes === null) return asksResponse<typeof ask | typeof closed>(ask, closed)
      return Response.json({ data: { keeperAsks: {
        __typename: 'KeeperAsksList', returned: 1, asks: [{ ...ask, id: askNode(ask) }],
        olderByKeeper: [{ keeperName: 'unattached', count: 1 }, { keeperName: 'private', count: 250 }],
      } } })
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByRole('button', { name: '답변 보내기' })
    expect(requests).toEqual([1440])
    expect(view.queryByText(/이전 요청 취소/)).toBeNull()
    const controls = within(view.getByRole('group', { name: '결정 조회 범위' }))
    const toggle = controls.getByRole('button', { name: '과거 질문 1건 더 보기' })
    toggle.focus()
    fireEvent.click(toggle)
    await view.findByText(/이전 요청 취소/)
    expect(view.getByRole('button', { name: '답변 보내기' })).toBeTruthy()
    expect(requests).toEqual([1440, null])
    expect(controls.getByRole('button', { name: '질문 이력 24시간으로' })).toBe(toggle)
    fireEvent.click(toggle)
    expect(await controls.findByRole('button', { name: '과거 질문 1건 더 보기' })).toBe(toggle)
    expect(document.activeElement).toBe(toggle)
    expect(requests).toEqual([1440, null, 1440])
    expect(view.queryByText(/이전 요청 취소/)).toBeNull()
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'task', id: 'team:42' })))
    await view.findByText(/이전 요청 취소/)
    expect(requests.at(-1)).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Task · team:42 필터 해제' }))
    await view.findByRole('button', { name: '과거 질문 1건 더 보기' })
    expect(requests.at(-1)).toBe(1440)
    expect(view.queryByText(/이전 요청 취소/)).toBeNull()
  })

  it('counts earlier questions for the picked Keeper and restores other owners when the filter is cleared', async () => {
    const requests: (number | null)[] = []
    window.localStorage.setItem(timelinePreferenceKey(authSession.value)!, JSON.stringify({
      compact: false, webhooks: 'all', filters: { keepers: ['studio'] },
    }))
    network({ extra: archivedQuestions(requests) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByRole('button', { name: '과거 질문 1건 더 보기' })
    fireEvent.click(view.getByRole('button', { name: 'studio 필터 해제' }))
    fireEvent.click(await view.findByRole('button', { name: '과거 질문 2건 더 보기' }))
    await view.findByText(/studio 일정 취소/)
    expect(view.getByText(/art 일정 취소/)).toBeTruthy()
    expect(requests).toEqual([1440, null])
  })

  it('keeps a historical Task searchable alongside a patch even when the current result is empty', async () => {
    const requests: (number | null)[] = []
    const scopes = [activityScope('patch', 'site').key, activityScope('task', 'team:42').key]
    window.localStorage.setItem(timelinePreferenceKey(authSession.value)!, JSON.stringify({
      compact: false, webhooks: 'all', filters: { keepers: ['studio'], scopes },
    }))
    network({ extra: archivedQuestions(requests) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: '과거 질문도 검색' }))
    await view.findByText(/studio 일정 취소/)
    expect(view.queryByText(/art 일정 취소/)).toBeNull()
    expect(requests).toEqual([1440, null])
  })

  it.each([
    { filters: { scopes: [webhookScope('builds').key] }, chip: '웹훅 설치 · builds' },
    { filters: { services: ['slack'] }, chip: 'Slack' },
    { filters: { keepers: ['unattached'] }, chip: 'unattached' },
  ])('restores earlier questions after removing a filter that excludes them ($chip)', async ({ filters, chip }) => {
    const requests: (number | null)[] = []
    window.localStorage.setItem(timelinePreferenceKey(authSession.value)!, JSON.stringify({
      compact: false, webhooks: 'all', filters,
    }))
    network({ extra: archivedQuestions(requests), activity: () => activityPage([incoming, hook]) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('scopes' in filters ? 'HTTP 202' : '#product-reviews')
    await waitFor(() => expect(requests).toEqual([1440]))
    expect(view.queryByRole('button', { name: /과거 질문/ })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: chip + ' 필터 해제' }))
    await view.findByRole('button', { name: '과거 질문 2건 더 보기' })
    expect(requests).toEqual([1440])
  })

  it('never reports an empty question queue or adds duplicate history counts when the response is inconsistent', async () => {
    const tally = { keeperName: 'unattached', count: 1 }
    network({ extra: url => {
      if (url.searchParams.get('operationName') !== 'ConnectorQuestionsQuery') return
      return Response.json({ data: { keeperAsks: {
        __typename: 'KeeperAsksList', returned: 0, asks: [], olderByKeeper: [tally, tally],
      } } })
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const controls = within(await view.findByRole('group', { name: '결정 조회 범위' }))
    fireEvent.click(await controls.findByText('결정 범위 · 일부'))
    for (const category of ['응답 대기', '답변·철회']) {
      expect(controls.getByText(category).nextElementSibling?.textContent).toBe('조회 불완전')
    }
    expect(controls.queryByRole('button', { name: /과거 질문/ })).toBeNull()
    expect(view.getByRole('button', { name: 'AskUser 다시 확인' })).toBeTruthy()
  })

  it('keeps a readable question locked while a namesake from another Keeper is writable', async () => {
    const sent: unknown[] = []
    network({ extra: (url, init) => {
      if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') return asksResponse(
        { ...ask, viewerCanAnswer: false },
        { ...ask, keeperName: 'studio', context: '내게 온 질문' })
      if (url.pathname === '/api/v1/keepers/ask-answer') {
        sent.push(JSON.parse(String(init?.body)))
        return Response.json(answerReceipt(sent.at(-1)))
      }
      return undefined
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const denied = within((await view.findByText(/이 Keeper에 답할 권한이 없습니다/)).closest('article')!)
    expect(denied.getByRole('button', { name: '서울' }).hasAttribute('disabled')).toBe(true)
    expect(denied.queryByRole('textbox')).toBeNull()
    expect(denied.queryByRole('button', { name: '답변 보내기' })).toBeNull()
    const send = view.getByRole('button', { name: '답변 보내기' })
    const allowed = within(send.closest('article')!)
    fireEvent.click(allowed.getByRole('button', { name: '서울' }))
    fireEvent.click(send)
    await waitFor(() => expect(sent).toHaveLength(1))
    expect(sent[0]).toMatchObject({ name: 'studio', ask_id: ask.askId })
  })

  it('joins resolved and open Asks by the event time and submits the displayed identities exactly once', async () => {
    const sent: unknown[] = []
    let answered = false
    const prompts = [
      question, { ...question, questionId: 'q2', header: '경유지', mode: 'MULTI' },
      { ...question, questionId: 'q3', header: '메모', choices: [] },
      { ...question, questionId: 'q4', header: '선택 사항', choices: [] },
    ]
    network({ extra: (url, init) => {
      if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') return asksResponse(
        { ...ask, questions: prompts, resolution: answered
          ? { __typename: 'KeeperAskAnswered', answeredAt: 600, answeredQuestionIds: prompts.map(q => q.questionId) }
          : ask.resolution },
        { ...ask, keeperName: 'private', context: '다른 사람의 질문' },
        { ...ask, askId: 'ask02', askedAt: 10, resolution: { __typename: 'KeeperAskWithdrawn', reason: '계획 변경', withdrawnAt: 500 } })
      if (url.pathname === '/api/v1/external-activity/answer') {
        expect(url.searchParams.get('keeper')).toBe(ask.keeperName)
        expect(url.searchParams.get('ask')).toBe(ask.askId)
        return Response.json({ keeper: ask.keeperName, ask_id: ask.askId, asked_at: 400, answered_at: 600, selections: [
          { question_id: 'q1', kind: 'chose', choice_ids: ['c2'] },
          { question_id: 'q2', kind: 'chose', choice_ids: ['c2', 'c1'] },
          { question_id: 'q3', kind: 'wrote', choice_ids: [] },
          { question_id: 'q4', kind: 'skipped', choice_ids: [] },
        ] })
      }
      if (url.searchParams.get('operationName') === 'ConnectorAskFollowupQuery') {
        expect(JSON.parse(url.searchParams.get('variables')!)).toEqual({ id: askNode(ask) })
        return Response.json({ data: { node: { __typename: 'KeeperAsk', id: askNode(ask), resolution: {
          __typename: 'KeeperAskAnswered', turn: { state: 'FINISHED', at: 700, disposition: 'FAILED' },
          toolResults: { succeeded: 2, failed: 1, unconfirmed: 0, latest: { tool: 'Bash', at: 690 } },
        } } } })
      }
      if (url.pathname === '/api/v1/keepers/ask-answer') {
        sent.push(JSON.parse(String(init?.body)))
        answered = true
        return Response.json(answerReceipt(sent.at(-1)))
      }
      return undefined
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const send = await view.findByRole('button', { name: '답변 보내기' })
    expect(view.queryByText(/다른 사람의 질문/)).toBeNull()
    expect(view.getAllByRole('article')[0]!.textContent).toContain('질문 철회')
    expect(send.closest('fieldset')?.disabled).toBe(false)
    expect(send.hasAttribute('disabled')).toBe(true)
    const card = within(send.closest('article')!)
    card.getByText(/그 대화에 있는 사람들이 볼 수 있습니다/)
    fireEvent.click(card.getAllByRole('button', { name: '인천' })[0]!)
    fireEvent.click(card.getAllByRole('button', { name: '서울' })[0]!)
    fireEvent.click(card.getAllByRole('button', { name: '서울' })[1]!)
    fireEvent.click(card.getAllByRole('button', { name: '인천' })[1]!)
    fireEvent.change(card.getAllByRole('textbox')[2]!, { target: { value: '  not saved locally  ' } })
    fireEvent.click(card.getAllByRole('button', { name: '건너뛰기' })[3]!)
    fireEvent.click(view.getByRole('button', { name: '도구 호출' }))
    await waitFor(() => expect(view.queryByText(/주말 여행/)).toBeNull())
    fireEvent.click(view.getByRole('button', { name: /응답 대기 1/ }))
    const again = await view.findByRole('button', { name: '답변 보내기' })
    expect(again.hasAttribute('disabled')).toBe(false)
    fireEvent.click(again)
    fireEvent.click(again)
    await view.findByText(/답변이 기록되었습니다/)
    expect(sent).toEqual([{ name: 'unattached', ask_id: 'ask01', answers: [
      { question_id: 'q1', response: { kind: 'chose', choice_ids: ['c2'] } },
      { question_id: 'q2', response: { kind: 'chose', choice_ids: ['c2', 'c1'] } },
      { question_id: 'q3', response: { kind: 'wrote', text: 'not saved locally' } },
      { question_id: 'q4', response: { kind: 'skipped' } },
    ] }])
    expect(JSON.stringify(window.localStorage)).not.toContain('not saved locally')
    await waitFor(() => expect(view.queryByRole('button', { name: '답변 보내기' })).toBeNull())
    fireEvent.click(view.getByRole('button', { name: '필터 초기화' }))
    await view.findByText('답변 기록', { selector: '.ct-outcome' })
    expect(view.getAllByRole('article')[0]!.textContent).toContain('답변 기록')
    expect(view.queryByText(/그 대화에 있는 사람들이 볼 수 있습니다/)).toBeNull()
    fireEvent.click(view.getByText(/질문과 선택 보기/))
    await view.findByText('직접 입력 · 본문 비공개')
    expect(view.getByText('건너뜀')).toBeTruthy()
    expect(view.getAllByText('서울', { selector: '.ct-selection bdi' })).toHaveLength(2)
    const offered = view.container.querySelector('.ct-offered')!
    fireEvent.click(offered.querySelector('summary')!)
    expect(offered.textContent).toContain('인천')
    expect(offered.textContent).toContain('해안 쪽')
    expect(offered.querySelector('.ct-selection')).toBeNull()
    expect(view.container.textContent).not.toContain('not saved locally')
    await view.findByText(/답을 받은 턴이 실패했습니다/)
    view.getByText(/도구 호출 성공 2번, 실패 1번 · 마지막 Bash/)
  })

  it('says an unread record is unread, not that nothing followed', () => {
    expect(turnText(null)).toBe('턴 기록을 읽지 못했습니다')
    expect(toolText(null)).toBe('도구 기록을 읽지 못했습니다')
    expect(turnText({ state: 'NOT_STARTED', at: null, disposition: null })).toBe('아직 답을 받은 턴이 없습니다')
    expect(toolText({ succeeded: 0, failed: 0, unconfirmed: 0, latest: null })).toBe('도구를 부른 기록이 없습니다')
  })

  it('refuses to display a stale, ambiguous or unknown selection as a recorded answer', () => {
    const closed = { ...ask, id: askNode(ask), questions: [{ ...question, mode: 'SINGLE' as const }],
      resolution: { __typename: 'KeeperAskAnswered' as const, answeredAt: 600, answeredQuestionIds: ['q1'] } }
    const choice = { question_id: 'q1', kind: 'chose', choice_ids: ['c1'] }
    const body = { keeper: ask.keeperName, ask_id: ask.askId, asked_at: 400, answered_at: 600, selections: [choice] }
    expect(decodeSelections(closed, body).get('q1')).toEqual({ kind: 'chose', ids: ['c1'] })
    for (const invalid of [
      { asked_at: 399 }, { keeper: 'another' }, { answered_at: 601 }, { ask_id: 'old' },
      { selections: [choice, choice] }, { selections: [{ ...choice, choice_ids: ['unknown'] }] },
      { selections: [{ ...choice, question_id: 'q2' }] }, { selections: [{ ...choice, choice_ids: ['c1', 'c2'] }] },
    ]) expect(() => decodeSelections(closed, { ...body, ...invalid })).toThrow()
  })

  it.each([
    ['remembered_withheld', '권한 재확인 중 실행 중단 · 이전 결정은 재사용 불가'],
    ['approve_stopped_denied', '승인 후 실행 중단 · 권한 또는 요청 조건 변경'],
    ['remembered_approve_stopped_timed_out', '이전 승인 사용 후 실행 중단 · 확인 시간 초과'],
  ] as const)('shows %s without offering the spent decision again', async (outcome, label) => {
    const stopped = { id: 'f'.repeat(64), keeper: 'studio', tool: 'deploy', approval_id: 'retry',
      asked_at: 600, ts: 700, outcome }
    network({ extra: url => url.pathname === '/api/v1/external-activity/decisions'
      ? Response.json({ schema: 'masc.tool_decisions.v1', next: null, entries: [stopped] })
      : undefined })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText(label)
    expect(view.queryByRole('button', { name: '이번만 승인' })).toBeNull()
    expect(view.queryByRole('button', { name: '거절' })).toBeNull()
  })

  it('retries the failed cursor and advances past a page outside the mounted roster', async () => {
    let fail = true
    const first = { id: 'f'.repeat(64), keeper: 'studio', tool: 'deploy', approval_id: 'decision-01', asked_at: 600,
      ts: 700, outcome: 'approve' }
    const hidden = { ...first, id: 'e'.repeat(64), keeper: 'private', tool: 'hidden-tool' }
    const cursors: (string | null)[] = []
    network({ extra: url => {
      if (url.searchParams.get('operationName') === 'KeeperToolApprovalsQuery') return Response.json({ data: {
        keeperToolApprovals: [{ id: 'tool:1', approvalId: first.approval_id, keeperName: first.keeper, tool: first.tool,
          toolCallId: 't1', viewerCanAnswer: true, args: '{}', question: 'Proceed?', because: '', askedAt: first.asked_at, timeoutSec: 120 }] } })
      if (url.pathname === '/api/v1/external-activity/decisions') {
        const before = url.searchParams.get('before')
        cursors.push(before)
        if (before && fail) { fail = false; return Response.json({}, { status: 403 }) }
        if (before === first.id) return Response.json({ schema: 'masc.tool_decisions.v1', next: hidden.id, entries: [hidden] })
        return Response.json({ schema: 'masc.tool_decisions.v1', next: before ? null : first.id, entries: before
          ? [{ ...first, id: 'b'.repeat(64), approval_id: 'older', asked_at: 300, ts: 310, outcome: 'timed_out' }] : [first] })
      }
      return undefined
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('이번 호출 승인')
    expect(view.queryByRole('button', { name: '이번만 승인' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '이전 도구 결정 더 보기' }))
    await view.findByText(/기록을 불러오지 못했습니다/)
    expect(view.getByText('이번 호출 승인')).toBeTruthy()
    expect(view.queryByRole('button', { name: '이번만 승인' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '도구 결정 다시 확인' }))
    await waitFor(() => expect(view.queryByRole('button', { name: '도구 결정 다시 확인' })).toBeNull())
    expect(cursors).toEqual([null, first.id, first.id])
    expect(view.container.textContent).not.toContain(hidden.tool)
    fireEvent.click(view.getByRole('button', { name: '이전 도구 결정 더 보기' }))
    await view.findByText('응답 기한 만료')
    expect(cursors.at(-1)).toBe(hidden.id)
    expect(view.queryByRole('button', { name: '이전 도구 결정 더 보기' })).toBeNull()
    expect(view.getAllByRole('article', { name: /studio · 도구 승인/ })).toHaveLength(2)
  })

  it('never reopens a known timeout on a failed or non-overlapping history refresh', async () => {
    const first = { id: 'f'.repeat(64), keeper: 'studio', tool: 'deploy', approval_id: 'newer', asked_at: 600,
      ts: 700, outcome: 'approve' }
    const expired = { ...first, id: 'a'.repeat(64), approval_id: 'expired', asked_at: 300, ts: 310, outcome: 'timed_out' }
    const wait = { approvalId: expired.approval_id, keeperName: 'studio', tool: expired.tool, toolCallId: 't1', viewerCanAnswer: true,
      args: '{}', question: 'Proceed?', because: '', askedAt: expired.asked_at, timeoutSec: 10 }
    let fail = false
    let posts = 0
    network({ extra: url => {
      if (url.searchParams.get('operationName') === 'KeeperToolApprovalsQuery') return Response.json({ data: {
        keeperToolApprovals: [wait, { ...wait, keeperName: 'art', toolCallId: 't2' }] } })
      if (url.pathname === '/api/v1/keepers/tool-approval') { posts++; return Response.json({}) }
      if (url.pathname !== '/api/v1/external-activity/decisions') return undefined
      if (fail) return Response.json({}, { status: 403 })
      const older = url.searchParams.has('before')
      return Response.json({ schema: 'masc.tool_decisions.v1', next: older ? null : first.id, entries: [older ? expired : first] })
    } })
    const readers = new Set(['studio', 'art'])
    const { result } = renderHook(() => useTimelineDecisions(readers, false))
    await waitFor(() => expect(result.current.pending).toBe(false))
    const original = result.current
    const stale = original.rows.find(row => row.keeper === 'studio' && row.outcome === 'waiting')!
    expect(original.canWrite(stale)).toBe(true)
    act(() => original.history.older.current())
    await waitFor(() => expect(result.current.rows.some(row => row.outcome === 'expired')).toBe(true))
    await act(async () => original.submit(stale, { kind: 'approval', decision: 'approve' }))
    expect(posts).toBe(0)
    fail = true
    act(() => result.current.history.refresh.current())
    await waitFor(() => expect(result.current.history.page?.issue).toBeTruthy())
    expect(result.current.rows.some(row => row.outcome === 'expired')).toBe(true)
    expect(result.current.canWrite(stale)).toBe(false)
    fail = false
    first.id = 'c'.repeat(64)
    first.approval_id = 'latest'
    act(() => result.current.refresh())
    await waitFor(() => expect(result.current.pending).toBe(false))
    expect(result.current.history.page?.rows.map(row => row.requestId)).toEqual(['latest'])
    expect(result.current.rows.filter(row => row.outcome === 'waiting').map(row => row.keeper)).toEqual(['art'])
    expect(result.current.canWrite(stale)).toBe(false)
  })

  it('finds the first pending decision in a lane even when newer events fill the visible page', async () => {
    const recent = Array.from({ length: 44 }, (_, i) => ({
      ...incoming, keeper: 'studio', ts: 700 - i, id: i.toString(16).padStart(64, '0'),
    }))
    network({
      activity: () => activityPage(recent),
      extra: url => url.searchParams.get('operationName') === 'ConnectorQuestionsQuery'
        ? asksResponse(ask, { ...ask, askId: 'older', askedAt: 350, questions: [{ ...question, header: '이전 일정' }] }) : undefined,
    })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByRole('button', { name: /응답 대기 2/ })
    fireEvent.change(view.getByLabelText('열 나누기'), { target: { value: 'keeper' } })
    await view.findByRole('button', { name: /더 보기 · .*건 남음/ })
    expect(view.queryByRole('article', { name: /unattached · AskUser/ })).toBeNull()
    const jump = view.getByRole('button', { name: 'unattached 응답 대기 2건 중 첫 번째로 이동' })
    fireEvent.click(jump)
    const target = await view.findByRole('article', { name: /unattached · AskUser · 여행 경로/ })
    expect(document.activeElement).toBe(target)
    expect(within(target).getByRole('button', { name: '인천' }).getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(within(target).getByRole('button', { name: '인천' }))
    fireEvent.click(jump)
    expect(document.activeElement).toBe(target)
    expect(within(target).getByRole('button', { name: '인천' }).getAttribute('aria-pressed')).toBe('true')
  })

  it('aligns simultaneous Keepers, carries the draft across layouts, and stores only the view', async () => {
    network({ extra: url => url.searchParams.get('operationName') === 'ConnectorQuestionsQuery'
      ? asksResponse(ask, { ...ask, askId: 'parallel', keeperName: 'art' }) : undefined })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const first = await view.findByRole('article', { name: /unattached · AskUser/ })
    fireEvent.click(within(first).getByRole('button', { name: '인천' }))
    const change = (label: string, value: string) => fireEvent.change(view.getByLabelText(label), { target: { value } })
    change('열 나누기', 'keeper')
    const selected = () => view.getByRole('article', { name: /unattached · AskUser/ })
    const other = () => view.getByRole('article', { name: /art · AskUser/ })
    fireEvent.click(view.getByRole('button', { name: 'unattached 응답 대기 1건 중 첫 번째로 이동' }))
    expect(document.activeElement).toBe(selected())
    expect(selected().closest('.ct-tick')).toBeTruthy()
    expect(selected().closest('.ct-tick')).toBe(other().closest('.ct-tick'))
    expect(selected().closest('.ct-cell')).not.toBe(other().closest('.ct-cell'))
    expect(within(selected()).getByRole('button', { name: '인천' }).getAttribute('aria-pressed')).toBe('true')
    change('시간축 단위', 'hour')
    change('열 나누기', 'account')
    expect(selected().closest('.ct-cell')).toBe(other().closest('.ct-cell'))
    expect(selected().closest('.ct-cell')?.getAttribute('aria-label')).toBe('서버 운영자')
    change('열 나누기', 'service')
    expect(selected().closest('.ct-cell')?.getAttribute('aria-label')).toBe('AskUser')
    expect(within(other()).getByRole('button', { name: '인천' }).getAttribute('aria-pressed')).toBe('false')
    const key = timelinePreferenceKey(authSession.value)!
    expect(JSON.parse(window.localStorage.getItem(key)!)).toMatchObject({ columns: 'service', scale: 'hour' })
    expect(window.localStorage.getItem(key)).not.toContain('ask01')
    change('열 나누기', 'stream')
    expect(within(selected()).getByRole('button', { name: '답변 보내기' }).hasAttribute('disabled')).toBe(false)
  })

  it('tells of the services of the Keepers this account may read, and starts with the one the link names', async () => {
    network()
    resetRouterForTests(connectorTimelinePath({ kind: 'services', keeper: 'art' }))
    const view = render(html`<${route} />`)
    const picker = await view.findByRole('combobox', { name: 'MCP 서비스의 Keeper' }) as HTMLSelectElement
    const listed = [...picker.options].map(option => option.value)
    expect(listed).toContain('studio')
    expect(listed).not.toContain('private')
    expect(picker.value).toBe('art')
  })

  it('keeps an opened account of a service when another Keeper this account may read is added', async () => {
    const roster = [...keepers]
    network({ roster })
    resetRouterForTests(connectorTimelinePath({ kind: 'services' }))
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: 'GitHub 계정별 점검' }))
    await view.findByRole('dialog', { name: 'GitHub 연결 점검' })
    roster.push({ name: 'added', ownership: operator })
    const read = readKeeperIdentityConnections()
    if (read.kind !== 'value') throw new Error('the services have been read')
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({
      byKeeper: new Map([...read.data.byKeeper, ['added', [github]]]),
    }))
    await act(async () => { await loadKeeperRosterSource('listing', 'manual') })
    const picker = view.getByLabelText('MCP 서비스의 Keeper') as HTMLSelectElement
    await waitFor(() => expect([...picker.options].map(option => option.value)).toContain('added'))
    expect(view.getByRole('dialog', { name: 'GitHub 연결 점검' })).toBeTruthy()
  })

  it('opens the records of one Task from its exact link, and all of them once the Task is let go', async () => {
    network({ githubTask: 'team:42', extra: url => url.searchParams.get('operationName') === 'ConnectorQuestionsQuery'
      ? asksResponse({ ...ask, taskId: 'team:42' }, { ...ask, askId: 'second', taskId: 'team:420', context: '별개 요청' })
      : undefined })
    resetRouterForTests(connectorTimelinePath({ kind: 'task', id: 'team:42' }))
    const view = render(html`<${route} />`)
    await view.findByText(/주말 여행/)
    await waitFor(() => expect(view.getAllByText('PR 조회')).toHaveLength(2))
    expect(view.queryByText(/별개 요청/)).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Task · team:42 필터 해제' }))
    await view.findByText(/별개 요청/)
    expect(currentRoute.value.query).toEqual({ view: 'connectors', mode: 'records' })
  })

  it('leaves unusable Task and Goal IDs off actionable decisions', async () => {
    const pending = {
      id: 'gate-1', keeper_name: 'studio', tool_name: 'record', input_hash: 'a'.repeat(64), sequence: 3,
      requested_at: 800, waiting_s: 30, turn_id: null, task_id: 'team:42', goal_id: 123, phase: 'queued',
      exact_attempt: { state: 'unbound' }, summary_status: 'not_requested', cable_handover: null, summary_attempt_disposition: { code: 'ready' },
      origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
      continuation_channel: { kind: 'keeper', keeper_name: 'studio' }, input_preview: '{}', input: {}, input_masked: false, original_input: null,
    }
    network({ githubTask: 'team:42', extra: url => {
      if (url.pathname === '/api/v1/external-activity/gate') return Response.json(gateSnapshot([
        { id: 'bad' }, pending, { ...pending, id: 'gate-2', goal_id: ' padded ' },
      ]))
      switch (url.searchParams.get('operationName')) {
        case 'ConnectorQuestionsQuery': return asksResponse(
          { ...ask, taskId: 'team:42', goalId: 'sk-hidden-value' },
          { ...ask, taskId: 'team:42', goalId: 'goal:uncatalogued', askId: 'unknown' },
          { ...ask, taskId: 'bad.task', goalId: null, askId: 'invalid' },
          { ...ask, taskId: 'x'.repeat(129), goalId: null, askId: 'too-long' })
      }
      return undefined
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await waitFor(() => expect(view.getAllByRole('button', { name: '이번만 승인' })).toHaveLength(2))
    expect(view.getAllByRole('link', { name: 'Goal 열기' })).toHaveLength(1)
    expect(view.queryByText(/sk-hidden-value/)).toBeNull()
    expect(view.getByRole('button', { name: 'Goal · goal:uncatalogued 범위만 보기' })).toBeTruthy()
    expect(view.queryByRole('button', { name: /padded|bad\.task|xxxxx/ })).toBeNull()
  })

  it('keeps the Task in the address across account switches', async () => {
    network({ extra: url => {
      switch (url.searchParams.get('operationName')) {
        case 'PersonalKeepersWireListQuery': return Response.json({ data: { personalKeepers: [
          { engineName: 'unattached', keeperId: 'mine', runtimeId: null, readers: 'OWNER_ONLY' },
        ] } })
        case 'KeeperIdentityConnectionsQuery': return Response.json({ data: { keeperIdentityConnections: [] } })
        case 'ConnectorQuestionsQuery': return asksResponse({ ...ask, taskId: 'team:42', goalId: 'Q4 Launch' })
      }
      return undefined
    } })
    resetRouterForTests(connectorTimelinePath({ kind: 'task', id: 'team:42' }))
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: '내 계정' }))
    expect(currentRoute.value.query).toEqual({ view: 'connectors', task: 'team:42', scope: 'personal' })
    fireEvent.click(await view.findByRole('button', { name: '서버 전체' }))
    expect(currentRoute.value.query).toEqual({ view: 'connectors', task: 'team:42' })
  })

  it('follows a personal settings link within owned receipts without entering an operator feed', async () => {
    authSession.value = makeSignedInSession({ accountId: 'me', role: 'worker' })
    const paths: string[] = []
    const reads: string[] = []
    network({ extra: url => {
      paths.push(url.pathname)
      if (url.searchParams.get('operationName') === 'PersonalKeepersWireListQuery') {
        return Response.json({ data: { personalKeepers: [
          { engineName: 'engine-01', keeperId: 'mine', runtimeId: null, readers: 'OWNER_ONLY' },
        ] } })
      }
      if (url.searchParams.get('operationName') === 'KeeperIdentityConnectionsQuery') {
        return Response.json({ data: { keeperIdentityConnections: [{ keeper: 'engine-01', connections: [] }] } })
      }
      if (url.pathname === '/api/v1/external-activity/mine') {
        reads.push(url.search)
        if (!url.searchParams.has('webhooks')) return activityPage([{ ...hook, keeper: 'engine-01', ts: 400 }], hook.id)
        return activityPage([
          { ...incoming, keeper: 'engine-01' },
          { ...incoming, service: 'discord', keeper: 'engine-01', id: 'd'.repeat(64), ts: 340, label: 'other-channel' },
        ])
      }
      return undefined
    } })
    resetRouterForTests(connectorTimelinePath({ kind: 'service', service: 'slack', keeper: 'engine-01' }, true))
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    expect(view.queryByText(/other-channel/)).toBeNull()
    expect(reads).toEqual(['', '?webhooks=hidden'])
    expect(paths).not.toContain('/api/v1/external-activity')
  })

  it('finds both message directions behind webhooks and returns to the same problems cursor', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    window.localStorage.setItem(key, JSON.stringify({ compact: false, webhooks: 'problems', filters: {} }))
    const issue = { ...hook, ts: 400, state: 'unconfirmed', http_status: 503 }
    const reply = { ...incoming, ts: 300, id: 'e'.repeat(64), label: 'shipping', kind: 'reply', state: 'confirmed' }
    const activity = vi.fn((url: URL) => {
      if (url.searchParams.get('webhooks') === 'hidden') return activityPage([incoming, reply])
      if (url.searchParams.has('before')) return activityPage([incoming])
      return activityPage([issue], issue.id)
    })
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 503')
    fireEvent.click(view.getByRole('button', { name: '대화만' }))
    await view.findByText('#product-reviews')
    expect(view.getByText('#shipping')).toBeTruthy()
    expect(view.queryByText('HTTP 503')).toBeNull()
    expect(view.queryByRole('button', { name: '이전 수발신 더 보기' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '발신' }))
    await waitFor(() => expect(view.queryByText('#product-reviews')).toBeNull())
    expect(view.getByText('#shipping')).toBeTruthy()
    expect(view.queryByText('HTTP 503')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '전체 대화' }))
    await view.findByText('#product-reviews')
    expect(view.queryByText('HTTP 503')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '대화만', pressed: true }))
    await view.findByText('HTTP 503')
    fireEvent.click(view.getByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText('#product-reviews')
    expect(view.queryByText('#shipping')).toBeNull()
    expect(activity.mock.calls.map(([url]) => Object.fromEntries(url.searchParams))).toEqual([
      { webhooks: 'problems' }, { webhooks: 'hidden' }, { webhooks: 'problems', before: issue.id },
    ])
  })

  it('restores Messages only on a fresh visit and retries from the last channel receipt', async () => {
    let retry = false
    const activity = vi.fn((url: URL) => {
      if (!url.searchParams.has('webhooks')) return activityPage([incoming, hook], hook.id)
      if (!retry) return Response.json({}, { status: 503 })
      return activityPage([{ ...incoming, id: 'd'.repeat(64), ts: 200, label: 'older-chat' }])
    })
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    fireEvent.click(view.getByRole('button', { name: '대화만' }))
    const again = await view.findByRole('button', { name: '수발신 다시 시도' })
    expect(view.getByText('#product-reviews')).toBeTruthy()
    retry = true
    fireEvent.click(again)
    await view.findByText('#older-chat')
    view.unmount()
    const restored = render(html`<${route} />`)
    await restored.findByText('#older-chat')
    expect(restored.getByRole('button', { name: '대화만', pressed: true })).toBeTruthy()
    fireEvent.click(restored.getByRole('button', { name: '필터 펼치기' }))
    expect(restored.getByRole('button', { name: '전체 대화', pressed: true })).toBeTruthy()
    expect(restored.queryByText('HTTP 202')).toBeNull()
    expect(activity.mock.calls.map(([url]) => url.search)).toEqual([
      '', '?webhooks=hidden&before=' + incoming.id, '?webhooks=hidden&before=' + incoming.id,
      '', '?webhooks=hidden&before=' + incoming.id,
    ])
  })

  it('counts only matching messages in the folded summary when an operation is selected', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    window.localStorage.setItem(key, JSON.stringify({
      compact: false, webhooks: 'all', filters: { services: ['slack'], messagesOnly: true },
    }))
    const reply = { ...incoming, ts: 300, id: 'd'.repeat(64), label: 'shipping', kind: 'reply', state: 'confirmed' }
    network({ roster: [{ name: 'unattached', ownership: operator }], activity: () => activityPage([incoming, reply, hook]) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    fireEvent.change(view.getByRole('combobox', { name: '작업' }), { target: { value: 'receipt:reply' } })
    fireEvent.click(view.getByRole('button', { name: '필터 접기' }))
    await waitFor(() => expect(view.queryByText('#product-reviews')).toBeNull())
    expect(view.getByText('#shipping')).toBeTruthy()
    expect(view.getByText('수신 0건 · 발신 1건')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '필터 펼치기' }))
    fireEvent.change(view.getByRole('combobox', { name: '작업' }), { target: { value: '' } })
    fireEvent.click(view.getByRole('button', { name: '필터 접기' }))
    await view.findByText('#product-reviews')
    expect(view.getByText('수신 1건 · 발신 1건')).toBeTruthy()
  })

  it('looks past a full Webhook page on a messenger link and restores the unfiltered cursor', async () => {
    const activity = vi.fn((url: URL) => {
      if (url.searchParams.get('webhooks') === 'hidden') return activityPage([incoming])
      if (url.searchParams.has('before')) return activityPage([{ ...incoming, label: 'restored' }])
      return activityPage([{ ...hook, ts: 400 }], hook.id)
    })
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'service', service: 'slack' }))
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    expect(activity.mock.calls.map(([url]) => url.search)).toEqual(['', '?webhooks=hidden'])
    expect(view.queryByRole('button', { name: '이전 수발신 더 보기' })).toBeNull()
    expect(view.queryByText('HTTP 202')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '내 보기로' }))
    await view.findByText('HTTP 202')
    expect(view.queryByText('#product-reviews')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText('#restored')
    expect(activity.mock.calls.at(-1)![0].search).toBe('?before=' + hook.id)
  })

  it('continues a saved channel selection after the last message, never after a Webhook', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const saved = { compact: false, webhooks: 'all', filters: { services: ['slack', 'discord'] } }
    window.localStorage.setItem(key, JSON.stringify(saved))
    const discord = { ...incoming, id: 'f'.repeat(64), service: 'discord', ts: 500, label: 'design' }
    const activity = vi.fn((url: URL) => {
      const before = url.searchParams.get('before')
      if (before === discord.id) return activityPage([incoming], incoming.id)
      if (before === incoming.id) return activityPage([{ ...incoming, id: 'e'.repeat(64), ts: 200, label: 'planning' }])
      return activityPage([discord, { ...hook, ts: 400 }], hook.id)
    })
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    expect(view.getAllByText('#design')).toHaveLength(1)
    fireEvent.click(view.getByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText('#planning')
    expect(view.getAllByText('#product-reviews')).toHaveLength(1)
    expect(activity.mock.calls.map(([url]) => Object.fromEntries(url.searchParams))).toEqual([
      {}, { webhooks: 'hidden', before: discord.id }, { webhooks: 'hidden', before: incoming.id },
    ])
    expect(JSON.parse(window.localStorage.getItem(key)!)).toEqual(saved)
  })

  it.each(['slack', 'discord'])('finds a saved %s tenant beyond Webhook traffic without adding a service filter', async service => {
    const key = timelinePreferenceKey(authSession.value)!
    const scope = activityScope('tenant', 'T1', service).key
    const saved = { compact: false, webhooks: 'problems', filters: { scopes: [scope] } }
    window.localStorage.setItem(key, JSON.stringify(saved))
    const issue = { ...hook, ts: 500, state: 'unconfirmed', http_status: 503 }
    const activity = vi.fn((url: URL) => url.searchParams.get('webhooks') === 'hidden'
      ? activityPage([
          { ...incoming, service, tenant_id: 'T10', label: 'other-room' },
          { ...incoming, service, id: '8'.repeat(64), ts: 200, tenant_id: 'T1' },
        ])
      : activityPage([issue], issue.id))
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    expect(view.queryByText('#other-room')).toBeNull()
    expect(activity.mock.calls.map(([url]) => url.search)).toEqual(['?webhooks=problems', '?webhooks=hidden'])
    expect(JSON.parse(window.localStorage.getItem(key)!)).toEqual(saved)
  })

  it('finds an unattached messenger in the picker and keeps it when also selecting Webhook', async () => {
    const newerHook = { ...hook, ts: 450 }
    const secondHook = { ...hook, ts: 400, id: '9'.repeat(64), http_status: 204 }
    const activity = vi.fn((url: URL) => {
      if (url.searchParams.has('webhooks')) return activityPage([incoming])
      if (url.searchParams.has('before')) return activityPage([secondHook, incoming], incoming.id)
      return activityPage([newerHook], hook.id)
    })
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    expect(view.queryByRole('button', { name: 'Slack만 보기' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '서비스' }))
    const slack = await view.findByRole('button', { name: 'Slack' })
    expect(slack.querySelector('small')).toBeNull()
    fireEvent.click(slack)
    await view.findByText('#product-reviews')
    fireEvent.click(view.getByRole('button', { name: 'Webhook' }))
    await view.findByText('HTTP 202')
    expect(view.getAllByText('#product-reviews')).toHaveLength(1)
    fireEvent.click(view.getByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText('HTTP 204')
    expect(view.getAllByText('#product-reviews')).toHaveLength(1)
    expect(activity.mock.calls.map(([url]) => url.search)).toEqual(['', '?webhooks=hidden', '?before=' + hook.id])
  })

  it('keeps new messages above a terminal mixed cursor and retries a transient channel failure', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const saved = { compact: false, webhooks: 'all', filters: { services: ['slack', 'webhook'] } }
    window.localStorage.setItem(key, JSON.stringify(saved))
    const late = { ...incoming, ts: 500, label: 'fresh' }
    const next = { ...incoming, ts: 490, id: '8'.repeat(64), label: 'second' }
    let failed = false
    const activity = vi.fn((url: URL) => {
      const before = url.searchParams.get('before')
      if (before === hook.id) return activityPage([{ ...hook, id: '7'.repeat(64), ts: 100, http_status: 204 }])
      if (!url.searchParams.has('webhooks')) return activityPage([hook], hook.id)
      if (!before) return activityPage([late], late.id)
      if (failed) return activityPage([next])
      failed = true
      return Response.json({}, { status: 503 })
    })
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#fresh')
    const more = () => view.getByRole('button', { name: '이전 수발신 더 보기' })
    fireEvent.click(more())
    await view.findByText('HTTP 204')
    expect(view.getByText('#fresh')).toBeTruthy()
    fireEvent.click(more())
    const retry = await view.findByRole('button', { name: '수발신 다시 시도' })
    expect(view.getByText('#fresh')).toBeTruthy()
    fireEvent.click(retry)
    await view.findByText('#second')
    expect(activity.mock.calls.slice(-2).map(([url]) => url.search)).toEqual(
      Array(2).fill('?webhooks=hidden&before=' + late.id))
    expect(view.queryByRole('button', { name: '이전 수발신 더 보기' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '필터 초기화' }))
    await waitFor(() => expect(view.queryByText('#fresh')).toBeNull())
    expect(view.queryByText('#second')).toBeNull()
    expect(view.getByText('HTTP 204')).toBeTruthy()
  })

  it('invalidates the whole timeline if access to the channel cursor is lost', async () => {
    let revoked = false
    const activity = vi.fn((url: URL) => {
      if (url.searchParams.has('before')) return Response.json({}, { status: 400 })
      return revoked ? activityPage([{ ...incoming, id: 'd'.repeat(64), label: 'still-readable' }])
        : activityPage([incoming, hook], hook.id)
    })
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'service', service: 'slack' }))
    const view = render(html`<${route} />`)
    const retry = await view.findByRole('button', { name: '수발신 다시 시도' })
    await waitFor(() => expect(view.queryByText('#product-reviews')).toBeNull())
    revoked = true
    fireEvent.click(retry)
    await view.findByText('#still-readable')
    expect(activity.mock.calls.map(([url]) => url.search)).toEqual(['', '?webhooks=hidden&before=' + incoming.id, ''])
  })

  it.each([
    ['repeated ID', { ...incoming, ts: 100 }],
    ['reversed tie', { ...incoming, id: 'f'.repeat(64), ts: 200 }],
    ['wrong service', { ...hook, id: 'c'.repeat(64), ts: 150 }],
  ] as const)('rejects an invalid channel page with a %s and retains its authorized boundary', async (_, last) => {
    const first = { ...incoming, id: '8'.repeat(64), ts: 200, label: 'not-admitted' }
    const activity = vi.fn((url: URL) => url.searchParams.has('webhooks')
      ? activityPage([first, last]) : activityPage([incoming, hook], hook.id))
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'service', service: 'slack' }))
    const view = render(html`<${route} />`)
    await view.findByRole('button', { name: '수발신 다시 시도' })
    expect(view.getAllByText('#product-reviews')).toHaveLength(1)
    expect(view.queryByText('#not-admitted')).toBeNull()
  })

  it('does not seek a different messenger for a saved Slack tenant', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const scopes = [activityScope('tenant', 'T1', 'slack').key]
    window.localStorage.setItem(key, JSON.stringify({
      compact: false, webhooks: 'all', filters: { services: ['discord'], scopes },
    }))
    const activity = vi.fn(() => activityPage([hook], hook.id))
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('수발신 1건')
    expect(view.container.querySelector('.ct-empty')?.textContent).not.toContain('이전 수발신')
    expect(activity).toHaveBeenCalledTimes(1)
  })

  it('discards a late filtered continuation after returning to the mixed timeline', async () => {
    let finish!: (value: Response) => void
    const pending = new Promise<Response>(resolve => { finish = resolve })
    const activity = vi.fn((url: URL) => url.searchParams.has('webhooks')
      ? pending : activityPage([hook], hook.id))
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'service', service: 'slack' }))
    const view = render(html`<${route} />`)
    await waitFor(() => expect(activity).toHaveBeenCalledTimes(2))
    fireEvent.click(view.getByRole('button', { name: '내 보기로' }))
    await view.findByText('HTTP 202')
    await act(async () => { finish(activityPage([incoming])); await pending })
    expect(view.queryByText('#product-reviews')).toBeNull()
    expect(activity).toHaveBeenCalledTimes(2)
  })

  it('retries a filtered continuation from its own boundary if the host repeats a row', async () => {
    let repeat = true
    const activity = vi.fn((url: URL) => {
      if (!url.searchParams.has('webhooks')) return activityPage([incoming, hook], hook.id)
      return activityPage([repeat ? incoming : { ...incoming, id: 'd'.repeat(64), ts: 100, label: 'earlier' }])
    })
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'service', service: 'slack' }))
    const view = render(html`<${route} />`)
    const retry = await view.findByRole('button', { name: '수발신 다시 시도' })
    expect(view.getAllByText('#product-reviews')).toHaveLength(1)
    repeat = false
    fireEvent.click(retry)
    await view.findByText('#earlier')
    expect(activity.mock.calls.slice(1).map(([url]) => url.searchParams.get('before'))).toEqual([incoming.id, incoming.id])
  })

  it('opens the requested receipt instead of the latest Webhook page and keeps its own pagination', async () => {
    const cursor = '8'.repeat(64)
    const older = { ...incoming, id: cursor, ts: incoming.ts }
    const activity = vi.fn((url: URL) => {
      if (!url.searchParams.has('from_id')) return activityPage([hook])
      if (url.searchParams.has('before')) return activityPage([older])
      return activityPage([incoming], incoming.id)
    })
    const { calls, originals } = network({ activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: incoming.id }))
    const view = render(html`<${route} />`)
    const selected = await view.findByText('선택한 기록')
    expect(selected.closest('article')?.textContent).toContain('product-reviews')
    expect(activity.mock.calls.map(([url]) => url.search)).toEqual(['?from_id=' + incoming.id])
    expect(view.getByRole('link', { name: '내 타임라인으로' }).getAttribute('href')).toBe('#' + records)
    fireEvent.click(view.getByRole('button', { name: '이전 수발신 더 보기' }))
    const link = await view.findByRole('link', { name: /Slack · .*부터 수발신 보기/ })
    expect(link.getAttribute('href')).toBe('#/keepers?view=connectors&receipt=' + cursor)
    expect(activity.mock.calls.at(-1)?.[0].searchParams.get('before')).toBe(incoming.id)
    expect(activity.mock.calls.at(-1)?.[0].searchParams.get('from_id')).toBe(incoming.id)
    expect(calls).toEqual([])
    expect(originals).toEqual([])
  })

  it('leaves private or unavailable linked activity out of the history, including malformed destinations', async () => {
    const activity = vi.fn(() => activityPage([{ ...incoming, keeper: 'private' }]))
    network({ activity })
    resetRouterForTests('/keepers?view=connectors&receipt=not-an-id&service=slack')
    const view = render(html`<${route} />`)
    await view.findByText(/수발신 기록 링크가 올바르지 않습니다/)
    expect(activity).not.toHaveBeenCalled()
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: incoming.id })))
    await view.findByText(/현재 계정에서 선택한 수발신 기록/)
    expect(view.queryByText(/product-reviews/)).toBeNull()
  })

  it('does not substitute an ordinary page or a different tenant for a linked receipt', async () => {
    let mixed = false
    const activity = vi.fn(() => mixed ? activityPage([
      { ...incoming, tenant_id: 'T1' },
      { ...incoming, id: '1'.repeat(64), tenant_id: 'T2', ts: 50 },
    ]) : activityPage([hook]))
    network({ activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: incoming.id }))
    const view = render(html`<${route} />`)
    await view.findByText(/현재 계정에서 선택한 수발신 기록/)
    expect(view.queryByText('전송 확인')).toBeNull()
    mixed = true
    fireEvent.click(view.getByRole('button', { name: '다시 확인' }))
    await waitFor(() => expect(activity).toHaveBeenCalledTimes(2))
    await view.findByText(/현재 계정에서 선택한 수발신 기록/)
    expect(view.queryByText(/product-reviews/)).toBeNull()
  })

  it.each([
    ['a noncanonical tenant', '1', incoming, { ...incoming, tenant_id: 'T2 ' }],
    ['a different room', '1', incoming, { ...incoming, label: 'product-reviews ' }],
    ['a different installation', '1', hook, { ...hook, installation: 'builds ' }],
    ['a larger id at the same timestamp', 'f', incoming, incoming],
  ] as const)('refuses %s within a linked page and across its cursor', async (_case, digit, first, changed) => {
    const invalid = { ...changed, id: digit.repeat(64) }
    let split = false
    network({ activity: url => !split ? activityPage([first, invalid])
      : url.searchParams.has('before') ? activityPage([invalid]) : activityPage([first], first.id) })
    resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: first.id }))
    const view = render(html`<${route} />`)
    await view.findByText(/현재 계정에서 선택한 수발신 기록/)
    split = true
    fireEvent.click(view.getByRole('button', { name: '다시 확인' }))
    fireEvent.click(await view.findByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText(/현재 계정에서 선택한 수발신 기록/)
    expect(view.queryAllByRole('article')).toHaveLength(0)
  })

  it('keeps equal-time records in server order across authorized owners of one Webhook port', async () => {
    const previous = { ...hook, id: 'a'.repeat(64), keeper: 'studio' }
    network({ activity: url => url.searchParams.has('before') ? activityPage([previous]) : activityPage([hook], hook.id) })
    resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: hook.id }))
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: '이전 수발신 더 보기' }))
    await waitFor(() => expect(view.getAllByRole('article')).toHaveLength(2))
    expect(view.getAllByRole('article')[0]?.getAttribute('aria-current')).toBe('location')
    expect(view.getAllByRole('article')[1]?.textContent).toContain('studio')
  })

  it.each([hook.id, 'broken'])('keeps the personal scope of an admin opening setup on receipt %s', async receipt => {
    const reads: URL[] = []
    network({ extra: url => {
      const operation = url.searchParams.get('operationName')
      if (operation === 'PersonalKeepersWireListQuery') return Response.json({ data: { personalKeepers: [
        { engineName: 'engine-01', keeperId: 'mine', runtimeId: null, readers: 'OWNER_ONLY' },
      ] } })
      if (operation === 'KeeperIdentityConnectionsQuery') return Response.json({ data: { keeperIdentityConnections: [] } })
      if (url.pathname.startsWith('/api/v1/external-activity')) {
        reads.push(url)
        return activityPage([{ ...hook, keeper: 'engine-01' }])
      }
      return undefined
    } })
    const address = connectorTimelinePath({ kind: 'receipt', id: receipt }, true)
    resetRouterForTests(address + '&setup=add')
    const view = render(html`<${route} />`)
    const dialog = await view.findByRole('dialog', { name: '연결 추가' })
    fireEvent.click(within(dialog).getByRole('button', { name: '닫기' }))
    expect(currentRoute.value.query).toEqual({ view: 'connectors', receipt, scope: 'personal' })
    if (receipt === hook.id) {
      await view.findByText('선택한 기록')
      expect(reads.map(url => url.pathname)).toEqual(['/api/v1/external-activity/mine'])
    } else {
      await view.findByText(/수발신 기록 링크가 올바르지 않습니다/)
      expect(reads).toEqual([])
    }
  })

  it('discards visible rows if a later linked page reports loss of access', async () => {
    const activity = vi.fn((url: URL) => url.searchParams.has('before')
      ? Response.json({}, { status: 400 }) : activityPage([incoming], incoming.id))
    network({ activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: incoming.id }))
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText(/현재 계정에서 선택한 수발신 기록/)
    expect(view.queryByText(/product-reviews/)).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '다시 확인' }))
    await view.findByText('선택한 기록')
    expect(activity.mock.calls.at(-1)?.[0].searchParams.has('before')).toBe(false)
  })

  it('opens a hidden Webhook receipt without replacing the saved timeline filters', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const saved = { compact: true, webhooks: 'hidden', filters: { services: ['slack'] } }
    window.localStorage.setItem(key, JSON.stringify(saved))
    const activity = vi.fn((url: URL) => url.searchParams.has('from_id') ? activityPage([hook]) : activityPage([incoming]))
    network({ activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: hook.id }))
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    expect(activity.mock.calls[0]?.[0].searchParams.get('webhooks')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '발신' }))
    fireEvent.change(view.getByRole('searchbox', { name: '수발신 검색' }), { target: { value: 'deploy' } })
    expect(JSON.parse(window.localStorage.getItem(key)!)).toEqual(saved)
    act(() => resetRouterForTests(records))
    await view.findByText('#product-reviews')
    expect(activity.mock.calls.at(-1)?.[0].searchParams.get('webhooks')).toBe('hidden')
    expect(view.getByRole('button', { name: 'Slack 필터 해제' })).toBeTruthy()
    expect(view.getByRole('button', { name: '목록', pressed: true })).toBeTruthy()
  })

  it('abandons an in-flight receipt read on a new link', async () => {
    let finish!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { finish = resolve })
    const activity = vi.fn((url: URL) => url.searchParams.get('from_id') === incoming.id
      ? pending : activityPage([hook]))
    network({ activity })
    resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: incoming.id }))
    const view = render(html`<${route} />`)
    await waitFor(() => expect(activity).toHaveBeenCalledTimes(1))
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: hook.id })))
    await view.findByText('HTTP 202')
    await act(async () => { finish(activityPage([incoming])); await pending })
    expect(view.queryByText(/product-reviews/)).toBeNull()
    expect(view.getByText('선택한 기록').closest('article')?.textContent).toContain('HTTP 202')
  })

  it('keeps a linked personal receipt in the owned reader even if the route omitted scope', async () => {
    authSession.value = makeSignedInSession({ accountId: 'me', role: 'worker' })
    const reads: URL[] = []
    const owned = { ...incoming, keeper: 'engine-01' }
    network({ extra: url => {
      const operation = url.searchParams.get('operationName')
      if (operation === 'PersonalKeepersWireListQuery') return Response.json({ data: { personalKeepers: [
        { engineName: 'engine-01', keeperId: 'mine', runtimeId: null, readers: 'OWNER_ONLY' },
      ] } })
      if (operation === 'KeeperIdentityConnectionsQuery') return Response.json({ data: { keeperIdentityConnections: [] } })
      if (url.pathname.startsWith('/api/v1/external-activity')) {
        reads.push(url)
        return activityPage([owned, { ...owned, id: '7'.repeat(64), ts: 60 }])
      }
      return undefined
    } })
    resetRouterForTests(connectorTimelinePath({ kind: 'receipt', id: incoming.id }))
    const view = render(html`<${route} />`)
    await view.findByText('선택한 기록')
    expect(reads.map(url => url.pathname)).toEqual(['/api/v1/external-activity/mine'])
    expect(view.getByRole('link', { name: /Slack · .*부터 수발신 보기/ }).getAttribute('href'))
      .toBe('#/keepers?view=connectors&receipt=' + '7'.repeat(64) + '&scope=personal')
    expect(view.getByRole('link', { name: '내 타임라인으로' }).getAttribute('href')).toBe('#' + records + '&scope=personal')
    expect(view.queryByRole('button', { name: '연결 추가' })).toBeNull()
  })

  it('uses personal engine names for private summaries and decisions, never reading the admin logs', async () => {
    authSession.value = makeSignedInSession({ accountId: 'me', role: 'worker' })
    const paths: string[] = []
    const { calls, originals } = network({ extra: (url, init) => {
      const op = url.searchParams.get('operationName')
      paths.push(op ?? url.pathname)
      if (op === 'PersonalKeepersWireListQuery') return Response.json({ data: { personalKeepers: [
        { engineName: 'engine-01', keeperId: 'mine', runtimeId: null, readers: 'OWNER_ONLY' },
      ] } })
      if (op === 'KeeperIdentityConnectionsQuery') return Response.json({ data: { keeperIdentityConnections: [
        { keeper: 'engine-01', connections: [{ providerId: 'github', providerLabel: 'GitHub', state: 'ON', detail: null }] },
      ] } })
      if (op === 'ConnectorQuestionsQuery') return asksResponse(ask, { ...ask, keeperName: 'engine-01', context: '내 질문' })
      if (url.pathname === '/api/v1/external-activity/mine') return activityPage([
        { ...incoming, keeper: 'engine-01' }, hook,
      ])
      if (url.pathname === '/api/v1/external-activity/mine/calls') return Response.json({
        schema: 'masc.personal_tool_activity.v1', health: 'ok', scanned: 1, keeper: url.searchParams.get('keeper'),
        entries: [{ tool: 'github_get_pr_info', ts: 200, duration_ms: 0, task_id: 'task-owner', outcome: 'succeeded', output: 'hidden' }],
      })
      if (url.pathname === '/api/v1/keepers/ask-answer') return Response.json({
        state: 'answered', ask_id: JSON.parse(String(init?.body)).ask_id, recorded: true,
      }, { status: 409 })
      return undefined
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText(/내 질문/)
    expect(view.queryByLabelText('원문 전용 호출 표시')).toBeNull()
    await view.findByText('PR 조회')
    await view.findByText('#product-reviews')
    expect(view.getByRole('button', { name: 'Task · task-owner 범위만 보기' })).toBeTruthy()
    const search = view.getByLabelText('Keeper, 서비스, 작업 검색')
    fireEvent.change(search, { target: { value: 'missing-alias' } })
    await waitFor(() => expect(view.queryByRole('article')).toBeNull())
    fireEvent.change(search, { target: { value: 'mine' } })
    await waitFor(() => expect(view.getAllByRole('article', { name: /^mine · / })).toHaveLength(3))
    fireEvent.click(view.getAllByRole('button', { name: 'mine Keeper만 보기' })[0]!)
    expect(view.getByRole('button', { name: 'mine 필터 해제' })).toBeTruthy()
    expect(view.queryByText('hidden')).toBeNull()
    expect(view.queryByText(/주말 여행/)).toBeNull()
    expect(view.queryByText('github-review')).toBeNull()
    expect(view.queryByRole('button', { name: '서버 전체' })).toBeNull()
    expect(view.queryByRole('button', { name: '연결 추가' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '인천' }))
    fireEvent.click(view.getByRole('button', { name: '답변 보내기' }))
    await view.findByText(/이미 답변한 질문/)
    expect(calls).toEqual([])
    expect(originals).toEqual([])
    expect(paths).not.toContain('/api/v1/external-activity')
    expect(paths).not.toContain('ConnectorPatchActivityQuery')
    expect(paths).not.toContain('/api/v1/gate/keepers')
    expect(paths).not.toContain('/api/v1/dashboard/gate')
    expect(paths).not.toContain('/api/v1/external-activity/gate')
    expect(paths).toContain('/api/v1/external-activity/mine/gate')
    expect(paths).not.toContain('/api/v1/external-activity/decisions')
    expect(paths).toContain('/api/v1/external-activity/mine/decisions')
  })

  it('keeps a personal turn on the summary route and refuses an unowned turn', async () => {
    authSession.value = makeSignedInSession({ accountId: 'me', role: 'worker' })
    const reads: string[] = []
    const { calls } = network({ extra: url => {
      const op = url.searchParams.get('operationName')
      if (op === 'PersonalKeepersWireListQuery') return Response.json({ data: { personalKeepers: [
        { engineName: 'engine-01', keeperId: 'mine', runtimeId: null, readers: 'OWNER_ONLY' },
      ] } })
      if (op === 'KeeperIdentityConnectionsQuery') return Response.json({ data: { keeperIdentityConnections: [
        { keeper: 'engine-01', connections: [{ providerId: 'github', providerLabel: 'GitHub', state: 'ON', detail: null }] },
      ] } })
      if (url.pathname === '/api/v1/external-activity/mine/calls') {
        reads.push(url.search)
        return Response.json({
          schema: 'masc.personal_tool_activity.v1', health: 'ok', scanned: 1, keeper: 'engine-01',
          window: { scope: 'turn', from: 160, until: 160.00000000000003, truncated: false, clock_reversed: true },
          entries: [{ tool: 'github_get_pr_info', ts: 160, duration_ms: 3, task_id: null, outcome: 'succeeded' }],
        })
      }
      return undefined
    } })
    const turn = { kind: 'turn', keeper: 'engine-01', turnRef: 'trace#7', from: 160, until: 160.00000000000003 } as const
    resetRouterForTests(connectorTimelinePath(turn, true))
    const view = render(html`<${route} />`)
    await view.findByText('PR 조회')
    expect(reads).toEqual(['?keeper=engine-01&limit=50&turn_ref=trace%237'])
    expect(view.getByText(/턴이 시작보다 이른 시각에 끝나/)).toBeTruthy()
    expect(view.queryByRole('button', { name: /이전 호출/ })).toBeNull()
    act(() => resetRouterForTests(connectorTimelinePath({ ...turn, keeper: 'other' }, true)))
    await view.findByText(/현재 계정에서 이 Keeper의 턴을 확인할 수 없습니다/)
    expect(view.queryByText(/턴이 시작보다 이른 시각에 끝나/)).toBeNull()
    expect(view.queryByText('PR 조회')).toBeNull()
    expect(reads).toHaveLength(1)
    expect(calls).toEqual([])
  })

  it('reads a summary period of a person\'s own Keeper from the server', async () => {
    authSession.value = makeSignedInSession({ accountId: 'me', role: 'worker' })
    const reads: string[] = []
    network({ extra: url => {
      const op = url.searchParams.get('operationName')
      if (op === 'PersonalKeepersWireListQuery') return Response.json({ data: { personalKeepers: [
        { engineName: 'engine-01', keeperId: 'mine', runtimeId: null, readers: 'OWNER_ONLY' },
      ] } })
      if (op === 'KeeperIdentityConnectionsQuery') return Response.json({ data: { keeperIdentityConnections: [
        { keeper: 'engine-01', connections: [{ providerId: 'github', providerLabel: 'GitHub', state: 'ON', detail: null }] },
      ] } })
      if (url.pathname === '/api/v1/external-activity/mine') return activityPage([])
      if (url.pathname.endsWith('/activity-summary')) return Response.json({
        keeper: url.pathname.split('/').at(-2), from: Number(url.searchParams.get('from')),
        until: Number(url.searchParams.get('until')), calls: 1, calls_outside_turns: 1, truncated: false,
        ledger_from: 0, counted_from: Number(url.searchParams.get('from')), turns: [], attention: [],
      })
      if (url.pathname === '/api/v1/external-activity/mine/calls') {
        reads.push(url.search)
        const from = url.searchParams.get('from')
        // The newest call is from 1970; only a period read answers a call of the period.
        return Response.json({
          schema: 'masc.personal_tool_activity.v1', health: 'ok', scanned: 1, keeper: url.searchParams.get('keeper'),
          entries: [{ tool: 'github_get_pr_info', ts: from ? Number(from) + 1 : 200, duration_ms: 0, task_id: null, outcome: 'succeeded' }],
          ...(from && { window: { from: Number(from), until: Number(url.searchParams.get('until')), truncated: false } }),
        })
      }
      return undefined
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('PR 조회')
    fireEvent.click(view.getByRole('button', { name: '요약' }))
    const keeper = await view.findByRole('button', { name: 'mine' })
    expect(keeper.closest('.as-keeper')).not.toBeNull()
    fireEvent.click(keeper)
    await waitFor(() => expect(reads.some(search => search.includes('&from='))).toBe(true))
    const asked = new URLSearchParams(reads.find(search => search.includes('&from='))!)
    expect(asked.get('keeper')).toBe('engine-01')
    expect(Number(asked.get('until')) - Number(asked.get('from'))).toBe(3600)
    expect(await view.findByText('PR 조회')).toBeTruthy()
  })

  it('distinguishes a patch service from a tool approval even with a refusal on the same page', async () => {
    const refusal = { id: 'f'.repeat(64), keeper: 'studio', tool: 'deploy', approval_id: 'decision-01',
      asked_at: 600, ts: 700, outcome: 'deny' }
    network({
      extra(url) {
        if (url.pathname === '/api/v1/external-activity/decisions') {
          return Response.json({ schema: 'masc.tool_decisions.v1', next: null, entries: [refusal] })
        }
        if (url.pathname === '/api/v1/external-activity/gate' && url.searchParams.get('resolution') === 'reject') {
          return Response.json({ ...gateSnapshot(), resolution_scope: 'reject' })
        }
        return undefined
      },
      patchbay: () => Response.json({ data: { patchbay: {
        refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
        patches: [{ id: 'site', name: 'site', cables: [{ id: 'send', lastFiredAt: 375,
          fromJack: 'domain:tasks.out.task_done', toJack: 'keeper:studio.in.inbox' }] }],
      } } }),
    })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const tool = { name: /studio · 도구 승인 · deploy/ }
    await view.findByRole('article', tool)
    fireEvent.click(view.getByRole('button', { name: '필터 펼치기' }))
    fireEvent.click(await view.findByRole('button', { name: 'Patchbay만 보기' }))
    await waitFor(() => expect(view.queryByRole('article', tool)).toBeNull())
    expect(view.queryByRole('group', { name: '결정 조회 범위' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Patchbay 필터 해제' }))
    fireEvent.click(await view.findByRole('button', { name: '도구 승인만 보기' }))
    fireEvent.click(view.getByRole('button', { name: '거절만 보기' }))
    await view.findByRole('button', { name: '거절만 보기', pressed: true })
    expect(view.getByRole('article', tool).dataset.outcome).toBe('rejected')
  })

  it('keeps a service refusal across a failed refresh and a switch off, and still lets the user clear it', async () => {
    const byKeeper = new Map([['studio', [github]]])
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper }))
    window.localStorage.setItem(timelinePreferenceKey(authSession.value)!, JSON.stringify({
      compact: false, webhooks: 'all', filters: { keepers: ['unattached'], services: ['slack', 'github'] },
    }))
    const item = { id: 'earlier', keeper_name: 'studio', tool_name: 'identity_call', event: 'resolved',
      turn_id: null, task_id: null, goal_id: null, decision: 'reject', decision_kind: 'reject',
      decision_reason: '취소', actor: null, decision_source: 'human_operator', resolved_at: 500,
      summary_status: 'not_requested', exact_attempt: { state: 'unbound' } }
    network({ activity: () => activityPage([incoming]), extra(url) {
      if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') return asksResponse(ask)
      if (url.pathname === '/api/v1/external-activity/gate' && url.searchParams.get('resolution') === 'reject') {
        return Response.json({ ...gateSnapshot([], [item]), resolution_scope: 'reject',
          identity_operations: [{ keeper: 'studio', approval_id: item.id, provider_id: 'github', remote_name: 'get_pr_info' }] })
      }
      return undefined
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const toggle = { name: '거절만 보기' }
    await view.findByText('#product-reviews')
    const services = await view.findByRole('navigation', { name: '서비스별 활동' })
    await within(services).findByRole('button', { name: /AskUser/ })
    expect(view.queryByRole('button', toggle)).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'unattached 필터 해제' }))
    fireEvent.click(await view.findByRole('button', toggle))
    const refusal = { name: /studio · GitHub · Gate · github_get_pr_info/ }
    await view.findByRole('article', refusal)

    // A failed refresh can neither confirm the mapping nor prove a detach.
    vi.mocked(readKeeperIdentityConnections).mockReturnValue({
      kind: 'value', stale: true, data: { byKeeper }, updatedAt: Date.now(),
      refreshError: { kind: 'server', status: 503, code: null, message: 'retry', retryable: true },
    })
    view.rerender(html`<${route} />`)
    await view.findByText(/조회가 불완전합니다/)
    expect(view.queryByRole('article')).toBeNull()
    expect(view.getByRole('button', { name: 'GitHub 필터 해제' })).toBeTruthy()
    expect(view.getByRole('button', { ...toggle, pressed: true })).toBeTruthy()
    const coverage = within(view.getByRole('group', { name: '결정 조회 범위' }))
    expect(coverage.getByRole('status').textContent).toContain('1건 (필터 적용 전)')

    const off: IdentityConnection = { ...github, state: { kind: 'off' } }
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper: new Map([['studio', [off]]]) }))
    view.rerender(html`<${route} />`)
    expect((await view.findByRole('article', refusal)).dataset.outcome).toBe('rejected')
    expect(coverage.getByRole('status').textContent).not.toContain('필터 적용 전')
    fireEvent.click(view.getByRole('button', { name: 'GitHub 필터 해제' }))
    fireEvent.click(view.getByRole('button', { ...toggle, pressed: true }))
    await view.findByText('#product-reviews')
    expect(view.queryByRole('button', toggle)).toBeNull()
  })

  it('counts only readable Gate refusals before and after filtering a partial page, separately from tool decisions', async () => {
    const queries: string[] = []
    const item = { id: 'old-refusal', keeper_name: 'unattached', tool_name: 'earlier_publish',
      event: 'resolved', turn_id: null, task_id: null, goal_id: null, decision: 'reject:취소',
      decision_kind: 'reject', decision_reason: '취소', actor: null, decision_source: 'human_operator',
      resolved_at: 500, summary_status: 'not_requested', exact_attempt: { state: 'unbound' } }
    network({ extra(url) {
      if (url.pathname === '/api/v1/external-activity/decisions') {
        return Response.json({ schema: 'masc.tool_decisions.v1', next: null, entries: [{
          id: 'f'.repeat(64), keeper: 'studio', tool: 'publish_asset', approval_id: 'tool-deny',
          asked_at: 600, ts: 700, outcome: 'deny',
        }] })
      }
      if (url.pathname !== '/api/v1/external-activity/gate') return
      queries.push(url.search)
      if (!url.searchParams.has('resolution')) return Response.json(gateSnapshot())
      const page = gateSnapshot([], [item, { ...item, id: 'download', tool_name: 'download_file' },
        { ...item, id: 'other-owner', keeper_name: 'not-readable' }])
      return Response.json({ ...page, resolution_scope: 'reject',
        recent_resolved_page: { ...page.recent_resolved_page, scan_exhausted: true } })
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    const status = view.getByLabelText('활동 상태')
    fireEvent.change(status, { target: { value: 'rejected' } })
    await view.findByText('Gate 거절 · 최근 24시간 중 일부 · 2건')
    const decisions = () => view.container.querySelectorAll('article[data-flow="decision"]')
    await waitFor(() => expect(decisions()).toHaveLength(3))
    const search = view.getByLabelText('Keeper, 서비스, 작업 검색')
    fireEvent.change(search, { target: { value: 'publish' } })
    await waitFor(() => expect(decisions()).toHaveLength(2))
    expect(view.getByRole('article', { name: /earlier_publish/ })).toBeTruthy()
    expect(view.getByRole('article', { name: /publish_asset/ })).toBeTruthy()
    const coverage = within(view.getByRole('group', { name: '결정 조회 범위' }))
    expect(coverage.getByRole('status').textContent).toContain('일부 · 2건 중 1건 일치')
    fireEvent.change(search, { target: { value: '' } })
    await waitFor(() => expect(decisions()).toHaveLength(3))
    expect(coverage.getByRole('status').textContent).not.toContain('1건 일치')
    expect(queries.at(-1)).toBe('?resolution=reject')
    fireEvent.change(status, { target: { value: '' } })
    await waitFor(() => expect(queries.at(-1)).toBe(''))
    expect(view.queryByText(/Gate 거절 · 최근/)).toBeNull()
  })

  it.each(['legacy', 'invalid', 'empty'])('confirms an empty Gate rejection search only with matching evidence (%s)', async mode => {
    network({ extra(url) {
      if (url.pathname !== '/api/v1/external-activity/gate' || !url.searchParams.has('resolution')) return
      const page = gateSnapshot()
      if (mode === 'legacy') return Response.json(page)
      return Response.json({ ...page, resolution_scope: 'reject',
        recent_resolved: mode === 'invalid' ? [null] : [] })
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    fireEvent.change(view.getByLabelText('활동 상태'), { target: { value: 'rejected' } })
    if (mode === 'empty') await view.findByText('Gate 거절 · 최근 24시간 · 0건')
    else {
      await view.findByText(mode === 'legacy' ? /최근 결정 확인 불가/ : /일부 기록 형식 오류/)
      expect(view.queryByText('Gate 거절 · 최근 24시간 · 0건')).toBeNull()
    }
  })

  it('asks the originating Keeper about just the checked approvals and returns to the cited record across filters', async () => {
    const approved = (id: string, time: number) => ({
      id, keeper_name: 'unattached', tool_name: 'outside_text_auto', event: 'resolved', turn_id: null,
      task_id: null, goal_id: null, decision: 'approve', decision_kind: 'approve', decision_reason: null,
      actor: 'not-part-of-the-question', decision_source: 'auto_judge', resolved_at: time,
      summary_status: 'not_requested', exact_attempt: { state: 'unbound' },
    })
    const posts: RequestInit[] = []
    const listeners = new Set<(frame: observer.ObserverFrame) => void>()
    const frames = vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    let approvals = [approved('appr-c', 900), approved('appr-a', 800), approved('appr-b', 850)]
    network({ extra(url, init) {
      if (url.pathname === '/api/v1/external-activity/gate') return Response.json(gateSnapshot([], approvals))
      if (url.pathname !== '/api/v1/keepers/chat/stream') return
      posts.push(init!)
      const operationId = JSON.parse(String(init?.body)).request_id
      return chatResponse([
        chatFrame(runStarted({ operationId, state: 'Running', queuedCount: 0 })),
        chatFrame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'answer-from-keeper' }), chatFrame(runFinished()),
      ])
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const run = within(await view.findByRole('region', { name: /unattached · 자동 승인/ }))
    const all = run.getByRole('checkbox') as HTMLInputElement
    fireEvent.click(all)
    fireEvent.click(run.getByRole('button', { expanded: false }))
    const middle = run.getByText('appr-b').closest('article')!
    fireEvent.click(within(middle).getByRole('checkbox'))
    expect(all.indeterminate).toBe(true)
    const pane = view.container.querySelector('.ct-pane')!
    Object.defineProperty(pane, 'clientWidth', { get: () => 1200 })
    Object.defineProperty(pane, 'clientHeight', { get: () => 800 })
    fireEvent.click(view.getByRole('button', { name: 'Keeper에게 묻기' }))
    const drawer = within(view.getByRole('dialog', { name: 'Keeper에게 묻기' }))
    const question = drawer.getByRole('textbox') as HTMLTextAreaElement
    fireEvent.change(question, { target: { value: 'Which were sent?' } })
    fireEvent.keyDown(question, { key: 'Enter', metaKey: true, isComposing: true })
    expect(posts).toEqual([])
    fireEvent.click(drawer.getByRole('button', { name: '보내기' }))
    // happy-dom takes the Markdown renderer's escaped-text path. The reply
    // still belongs to the same exchange as its selected sources.
    await waitFor(() => expect(drawer.getByRole('article').textContent).toContain('answer-from-keeper'))
    expect(posts).toHaveLength(1)
    const request = JSON.parse(String(posts[0]?.body))
    expect(request.name).toBe('unattached')
    expect(request.message).toBe('Which were sent?')
    expect(request.channel).toBeUndefined()
    expect(request.admission_intent).toBeUndefined()
    expect(request.surface_context.fields.map(({ v }: { v: { request_id: string } }) => v.request_id))
      .toEqual(['appr-a', 'appr-c'])
    expect(request.surface_context.fields[0].v).toMatchObject({
      tool: 'outside_text_auto', decision_source: 'auto_judge', outcome: 'approved', at: new Date(800000).toISOString(),
    })
    expect(request.surface_context.fields[0].v).not.toHaveProperty('actor')
    fireEvent.click(drawer.getByRole('button', { name: /기록 1 .*원본 보기/ }))
    const cited = view.container.querySelector('[data-cited]')
    expect(cited).toBeTruthy()
    expect(document.activeElement).toBe(cited)
    question.focus()
    expect(document.activeElement).toBe(question)
    approvals = [{ ...approved('appr-new', 950), decision_source: 'human_operator' }, ...approvals]
    await act(async () => {
      for (const listener of [...listeners]) {
        listener({ id: 'approval-refresh', event: 'approval:resolved', data: {}, raw: '{}' })
      }
    })
    await view.findByText('appr-new')
    expect(document.activeElement).toBe(question)
    frames.mockRestore()
    fireEvent.click(view.getByRole('button', { name: '대화로 돌아가기' }))
    fireEvent.change(question, { target: { value: 'follow-up' } })
    fireEvent.click(drawer.getByRole('button', { name: '질문 패널 닫기' }))
    fireEvent.click(view.getByRole('button', { name: '선택 해제' }))
    const search = view.getByLabelText('Keeper, 서비스, 작업 검색') as HTMLInputElement
    fireEvent.change(search, { target: { value: 'appr-b' } })
    await waitFor(() => expect(view.queryByText('appr-a')).toBeNull())
    fireEvent.click(view.getByRole('button', { name: '질문 다시 열기' }))
    fireEvent.click(view.getByRole('button', { name: /기록 1 .*원본 보기/ }))
    expect((await view.findByText('appr-a')).closest('article')?.dataset.cited).toBe('true')
    fireEvent.click(view.getByRole('button', { name: '대화로 돌아가기' }))
    expect(search.value).toBe('appr-b')
    expect(view.queryByText('appr-a')).toBeNull()
    expect((within(view.getByRole('dialog')).getByRole('textbox') as HTMLTextAreaElement).value).toBe('follow-up')
    expect(posts).toHaveLength(1)
  })

  it('groups an identity Gate by an exact visible projection without inspecting private input', async () => {
    const gate = {
      id: 'approval', keeper_name: 'studio', tool_name: 'identity_call', input_hash: 'a'.repeat(64), sequence: 3,
      requested_at: 790, waiting_s: 30, turn_id: null, task_id: null, goal_id: null, phase: 'queued',
      exact_attempt: { state: 'unbound' }, summary_status: 'not_requested', cable_handover: null, summary_attempt_disposition: { code: 'ready' },
      origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
      continuation_channel: { kind: 'keeper', keeper_name: 'studio' },
    }
    const label = { keeper: 'studio', approval_id: gate.id, provider_id: 'github', remote_name: 'get_pr_info' }
    const history = { ...gate, id: 'done', event: 'resolved', decision: 'reject:취소', decision_kind: 'reject',
      decision_reason: '취소', resolved_at: 900, actor: 'operator', decision_source: 'human_operator' }
    network({ extra: url => url.pathname === '/api/v1/external-activity/gate' ? Response.json({
      ...gateSnapshot([gate, { ...gate, id: 'mismatch', input_preview: '{}', input_masked: false, original_input: null,
        input: { provider_id: 'notion', remote_name: 'get_pr_info', arguments: { provider_id: 'github' } } },
        { ...gate, id: 'other' }, { ...gate, id: 'multiple' }, { ...gate, id: 'legacy' }],
        [history, { ...history, keeper_name: 'unattached', id: 'disconnected' },
          { ...history, keeper_name: 'unattached', id: 'other-post' }]),
      identity_operations: [
        { keeper: 'unattached', approval_id: 'disconnected', provider_id: 'slack', remote_name: 'post_message' },
        { keeper: 'unattached', approval_id: 'other-post', provider_id: 'slack', remote_name: 'send_message' },
        label, { ...label, approval_id: 'done' }, { ...label, approval_id: 'mismatch' },
        { ...label, approval_id: 'other', keeper: 'art' }, { ...label, approval_id: 'multiple' },
        { ...label, approval_id: 'multiple', remote_name: 'another_tool' }],
    }) : undefined })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const detached = await view.findByRole('article', { name: /unattached · Gate · slack_post_message/ })
    expect(within(detached).getByText('Slack · 메시지 보내기')).toBeTruthy()
    expect(within(detached).queryByRole('button', { name: '이번만 승인' })).toBeNull()
    const identity = { name: /studio · GitHub · Gate · github_get_pr_info/ }
    await waitFor(() => expect(view.getAllByRole('article', identity)).toHaveLength(2))
    expect(view.getAllByRole('article', { name: /studio · Gate · identity_call/ })).toHaveLength(4)
    const pending = view.getAllByRole('article', identity).find(node => node.dataset.outcome === 'waiting')!
    expect(within(pending).queryByRole('button', { name: '이번만 승인' })).toBeNull()
    expect(pending.querySelector('[data-testid="ct-tool-args"]')).toBeNull()
    fireEvent.change(view.getByLabelText('Keeper, 서비스, 작업 검색'), { target: { value: 'github_get_pr_info' } })
    await waitFor(() => expect(view.queryByRole('article', { name: /studio · Gate · identity_call/ })).toBeNull())
    expect(view.getAllByRole('article', identity)).toHaveLength(2)
    fireEvent.change(view.getByLabelText('Keeper, 서비스, 작업 검색'), { target: { value: '슬랙' } })
    const found = await view.findByRole('article', { name: /unattached · Gate · slack_post_message/ })
    expect(view.queryAllByRole('article', identity)).toHaveLength(0)
    fireEvent.click(within(found).getByRole('button', { name: 'Gate만 보기' }))
    const operations = await view.findByRole('combobox', { name: '작업' })
    const option = within(operations).getByRole('option', { name: /slack_post_message/ }) as HTMLOptionElement
    expect(within(operations).getByRole('option', { name: /slack_send_message/ })).toBeTruthy()
    fireEvent.change(operations, { target: { value: option.value } })
    await waitFor(() => expect(view.queryByRole('article', { name: /slack_send_message/ })).toBeNull())
    expect(view.getByRole('article', { name: /slack_post_message/ })).toBeTruthy()
  })

  it.each([' read-1 ', '\u00a0'])('keeps approvals in the service column and writes the exact call %j', async toolCallId => {
    const sent: unknown[] = []
    const pending = { id: 'tool:1', approvalId: 'review-1', keeperName: 'studio', tool: 'github_get_pr_info',
      toolCallId, viewerCanAnswer: true, args: '{}', question: '조회 허용', because: '', askedAt: 700, timeoutSec: 60 }
    network({ extra: (url, init) => {
      if (url.searchParams.get('operationName') === 'KeeperToolApprovalsQuery') return Response.json({ data: {
        keeperToolApprovals: sent.length ? [] : [pending, { ...pending, id: 'tool:2', keeperName: 'unattached',
          approvalId: 'review-2', toolCallId: 'read-1', question: '연결 없음' }],
      } })
      if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') return asksResponse({
        ...ask, keeperName: 'studio', questions: [{ ...question, header: pending.tool }] })
      if (url.pathname === '/api/v1/keepers/tool-approval') {
        sent.push(JSON.parse(String(init?.body)))
        return Response.json(toolReceipt(sent.at(-1)))
      }
      return undefined
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const attached = { name: /studio · GitHub · 도구 승인/ }
    const other = { name: /unattached · 도구 승인/ }
    await view.findByRole('article', attached)
    fireEvent.change(view.getByLabelText('열 나누기'), { target: { value: 'service' } })
    const lane = view.getByRole('article', attached).closest('.ct-cell')
    expect(lane?.getAttribute('aria-label')).toBe('GitHub')
    expect(view.getByRole('article', other).closest('.ct-cell')?.getAttribute('aria-label')).toBe('도구 승인')
    fireEvent.click(within(view.container.querySelector<HTMLElement>('.ct-grid-head')!)
      .getByRole('button', { name: 'GitHub만 보기' }))
    await waitFor(() => expect(view.queryByRole('article', other)).toBeNull())
    fireEvent.click(view.getByRole('button', { name: '결정' }))
    await waitFor(() => expect(view.getAllByRole('article')).toHaveLength(1))
    fireEvent.click(view.getByRole('button', { name: '이번만 승인' }))
    await waitFor(() => expect(sent).toEqual([{ name: 'studio', approval_id: 'review-1', tool_call_id: toolCallId, decision: 'approve' }]))
  })

  it('distinguishes a late tool decision and a Gate rejection with its audit receipt', async () => {
    const bodies: unknown[] = []
    const gate = {
      id: 'approval-1', keeper_name: 'studio', tool_name: 'record', input_hash: 'a'.repeat(64), sequence: 3,
      requested_at: 800, waiting_s: 30, turn_id: null, task_id: null, goal_id: null, phase: 'queued',
      exact_attempt: { state: 'unbound' }, summary_status: 'not_requested', cable_handover: null, summary_attempt_disposition: { code: 'ready' },
      origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
      continuation_channel: { kind: 'keeper', keeper_name: 'studio' }, input_preview: '{}', input: {}, input_masked: false, original_input: null,
    }
    network({ extra: (url, init) => {
      if (url.searchParams.get('operationName') === 'KeeperToolApprovalsQuery') return Response.json({ data: {
        keeperToolApprovals: bodies.length ? [] : [{ id: 'tool:1', approvalId: 'a1', keeperName: 'art', tool: 'write',
          toolCallId: 't1', viewerCanAnswer: true, args: '{"password":"do-not-print"}', question: 'Proceed?', because: 'Confirm', askedAt: 700, timeoutSec: 60 }],
      } })
      if (url.pathname === '/api/v1/external-activity/gate') return Response.json(bodies.length < 2 ? gateSnapshot([gate])
        : gateSnapshot([], [{ ...gate, event: 'resolved', decision: 'reject:취소', decision_kind: 'reject',
          decision_reason: '취소', resolved_at: 900, actor: 'operator', decision_source: 'human_operator' }]))
      if (url.pathname === '/api/v1/keepers/tool-approval') {
        bodies.push(JSON.parse(String(init?.body)))
        return Response.json(toolReceipt(bodies.at(-1), 'remembered'))
      }
      if (url.pathname === '/api/v1/dashboard/gate/resolve') {
        bodies.push(JSON.parse(String(init?.body)))
        return Response.json({ ok: true, id: gate.id, decision: 'reject', rule_id: null, rule_expires_at: null,
          audit_receipts: [{ event: 'resolved', recorded: true }] })
      }
      return undefined
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const tool = within(await view.findByRole('article', { name: /art · 도구 승인/ }))
    expect(view.container.textContent).not.toContain('do-not-print')
    fireEvent.click(tool.getByRole('button', { name: '이번만 승인' }))
    await view.findByText(/재시도 시 적용할/)
    const card = within(await view.findByRole('article', { name: /studio · Gate/ }))
    const reject = card.getByRole('button', { name: '거절' })
    expect(reject.hasAttribute('disabled')).toBe(true)
    fireEvent.change(card.getByRole('textbox'), { target: { value: '취소' } })
    fireEvent.click(reject)
    await view.findByText(/취소/)
    expect(bodies).toEqual([
      { name: 'art', approval_id: 'a1', tool_call_id: 't1', decision: 'approve' },
      { id: gate.id, decision: 'reject', reason: '취소', remember_rule: false },
    ])
  })

  it('leaves read-only questions visible, excludes malformed asks, and cannot answer either', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    network({ extra: url => url.searchParams.get('operationName') === 'ConnectorQuestionsQuery'
      ? asksResponse(ask, { ...ask, askId: 'bad', context: 'unknown', resolution: { __typename: 'KeeperAskOpen', open: false } })
      : undefined })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText(/주말 여행/)
    expect(view.queryByText('unknown')).toBeNull()
    expect(view.queryByRole('button', { name: '답변 보내기' })).toBeNull()
    expect(view.getByRole('button', { name: '인천' }).hasAttribute('disabled')).toBe(true)
    expect(view.getByText(/형식이 다른 요청 제외/)).toBeTruthy()
  })

  it('separates chat, webhook and device routes and only offers tool settings for operator Keepers', async () => {
    const { calls } = network()
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    const add = view.getByRole('button', { name: '연결 추가' })
    add.focus()
    fireEvent.click(add)
    const search = await view.findByRole('searchbox', { name: '연결 검색' }, { timeout: 5000 })
    const before = [...calls]
    fireEvent.change(search, { target: { value: '슬랙' } })
    expect(view.getByRole('link', { name: 'Slack' }).getAttribute('href')).toBe('#/settings/connectors?connector=slack')
    expect(view.getByRole('link', { name: /Slack 채널 알림/ }).getAttribute('href')).toContain('choice=wh-slack')
    fireEvent.change(search, { target: { value: 'MIDI' } })
    expect(view.getByRole('dialog').querySelector('a')?.getAttribute('href')).toContain('choice=sig-midi')
    fireEvent.change(search, { target: { value: '파일 변경' } })
    expect(view.getByRole('link', { name: /파일시스템/ }).getAttribute('href')).toContain('choice=sig-fs_watch')
    fireEvent.change(search, { target: { value: 'GitHub' } })
    const keeper = view.getByRole('combobox', { name: '외부 도구를 사용할 Keeper' }) as HTMLSelectElement
    expect([...keeper.options].map(option => option.value).filter(Boolean).sort()).toEqual(['art', 'offline', 'studio', 'unattached'])
    fireEvent.change(keeper, { target: { value: 'studio' } })
    expect(view.getByRole('link', { name: '도구 설정' }).getAttribute('href')).toBe('#/keepers/studio/config?section=oauth')
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(view.queryByRole('dialog')).toBeNull()
    expect(document.activeElement).toBe(add)
    expect(calls).toEqual(before)
  })

  it('keeps matching Keeper tools available when a device also matches the query', async () => {
    const catalog = vi.fn((url: URL) => Response.json({
      keeper: url.searchParams.get('keeper'),
      providers: [
        { provider: 'googledocs', provider_label: 'Google Docs', attached: false },
        { provider: 'shortcut', provider_label: 'Shortcut', attached: false },
      ],
    }))
    network({ catalog })
    resetRouterForTests(records + '&setup=add')
    const view = render(html`<${route} />`)
    const search = await view.findByRole('searchbox', { name: '연결 검색' }, { timeout: 5000 })
    fireEvent.change(search, { target: { value: 'doc' } })
    // Docker and Thunderbolt Dock are device examples. Docs is a Keeper tool.
    const dialog = view.getByRole('dialog')
    expect(dialog.querySelector('a[href*="choice=sig-process_watch"]')).not.toBeNull()
    expect(catalog).not.toHaveBeenCalled()
    fireEvent.change(view.getByRole('combobox', { name: '외부 도구를 사용할 Keeper' }), { target: { value: 'studio' } })
    const target = '#/keepers/studio/config?section=oauth&provider=googledocs'
    expect((await view.findByRole('link', { name: 'Google Docs 설정' })).getAttribute('href')).toBe(target)
    fireEvent.change(search, { target: { value: 'Shortcut' } })
    expect(view.getByRole('link', { name: 'Shortcut 설정' }).getAttribute('href'))
      .toBe('#/keepers/studio/config?section=oauth&provider=shortcut')
    for (const term of ['docs', 'doc']) {
      fireEvent.change(search, { target: { value: term } })
      expect(view.getByRole('link', { name: 'Google Docs 설정' }).getAttribute('href')).toBe(target)
    }
    expect(catalog.mock.calls.map(([url]) => url.searchParams.get('keeper'))).toEqual(['studio'])
    fireEvent.click(view.getByRole('button', { name: '기기·시스템' }))
    expect(view.queryByRole('link', { name: 'Google Docs 설정' })).toBeNull()
    expect(dialog.querySelector('a[href*="choice=sig-process_watch"]')).not.toBeNull()
  })

  it('finds a Keeper tool by a word its declaration gives, not only by its English name', async () => {
    network({ catalog: url => Response.json({
      keeper: url.searchParams.get('keeper'),
      providers: [
        { provider: 'googlecalendar', provider_label: 'Google Calendar', keywords: ['구글', '캘린더', '일정'], attached: false },
        { provider: 'gmail', provider_label: 'Gmail', keywords: ['구글', '메일'], attached: false },
      ],
    }) })
    resetRouterForTests(records + '&setup=add')
    const view = render(html`<${route} />`)
    const search = await view.findByRole('searchbox', { name: '연결 검색' }, { timeout: 5000 })
    fireEvent.change(search, { target: { value: '캘린더' } })
    fireEvent.change(view.getByRole('combobox', { name: '외부 도구를 사용할 Keeper' }), { target: { value: 'studio' } })
    expect((await view.findByRole('link', { name: 'Google Calendar 설정' })).getAttribute('href'))
      .toBe('#/keepers/studio/config?section=oauth&provider=googlecalendar')
    expect(view.queryByRole('link', { name: 'Gmail 설정' })).toBeNull()
    fireEvent.change(search, { target: { value: '구글' } })
    expect(view.getByRole('link', { name: 'Gmail 설정' })).not.toBeNull()
    expect(view.getByRole('link', { name: 'Google Calendar 설정' })).not.toBeNull()
  })

  it('requests only the linked turn, clears it on filter removal, and refuses an empty period', async () => {
    const turn = { kind: 'turn', keeper: 'studio', turnRef: 'trace#studio#4', from: 100.25, until: 160.5 } as const
    const requested: object[] = []
    const { calls } = network({ extra: (url, init) => {
      const read = toolCallsRead(url, init)
      if (read?.kind !== 'turn') return
      requested.push(read)
      return toolCallsReply(read, { from: turn.from, until: turn.until, calls: [
        { tool: 'github_get_pr_info', ts: 150, executionId: 'shared', durationMs: 15, output: 'clipped preview' },
      ] })
    } })
    resetRouterForTests(connectorTimelinePath(turn))
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    expect(requested).toMatchObject([{ keeper: 'studio', turnRef: turn.turnRef, limit: 50 }])
    expect(calls).toEqual([])
    expect(view.getAllByRole('article').map(row => row.getAttribute('aria-label'))).toEqual(['studio · GitHub · PR 조회'])
    fireEvent.click(view.getByRole('button', { name: /이 턴 .*필터 해제/ }))
    await waitFor(() => expect(calls).toContain('studio'))
    expect(requested).toHaveLength(1)
    act(() => resetRouterForTests(connectorTimelinePath({ ...turn, from: 160.5, until: 100.25 })))
    await view.findByText(/턴 기록 링크가 올바르지 않습니다/)
  })

  it.each([
    { clockReversed: true, truncated: false },
    { clockReversed: true, truncated: true },
    { clockReversed: false, truncated: true },
    { clockReversed: false, truncated: false },
  ])('keeps the clock warning independent of pagination %o', async ({ clockReversed, truncated }) => {
    const turn = { kind: 'turn', keeper: 'studio', turnRef: 'trace#5', from: 160, until: 160.00000000000003 } as const
    const { calls } = network({ extra: (url, init) => {
      const read = toolCallsRead(url, init)
      if (read?.kind !== 'turn') return
      return toolCallsReply(read, { health: 'coverage_gap', from: turn.from, until: turn.until, truncated, clockReversed })
    } })
    resetRouterForTests(connectorTimelinePath(turn))
    const view = render(html`<${route} />`)
    await view.findByText(/조회 실패 또는 일부 기록/)
    expect(view.getByText(/기록 공백/)).toBeTruthy()
    expect(!!view.queryByText(/턴이 시작보다 이른 시각에 끝나/)).toBe(clockReversed)
    expect(!!view.queryByRole('button', { name: /이전 호출/ })).toBe(truncated)
    fireEvent.click(view.getByRole('button', { name: /이 턴 .*필터 해제/ }))
    await waitFor(() => expect(calls).toContain('studio'))
    expect(view.queryByText(/턴이 시작보다 이른 시각에 끝나/)).toBeNull()
  })

  it('keeps the new turn when the previous turn between the same bounds arrives late', async () => {
    const target = { kind: 'turn', keeper: 'art', from: 130, until: 160.5 } as const
    const path = (turnRef: string) => connectorTimelinePath({ ...target, turnRef })
    const answer = (read: ToolCallsRead, tool: string, executionId: string) => toolCallsReply(read, {
      from: target.from, until: target.until, calls: [{ ts: 150, durationMs: 7, output: 'done', tool, executionId }],
    })
    const turns: string[] = []
    let finish!: () => void
    const previous = new Promise<void>(resolve => { finish = resolve })
    network({ extra: (url, init) => {
      const read = toolCallsRead(url, init)
      if (read?.keeper !== target.keeper) return
      turns.push(read.turnRef)
      return read.turnRef === 'trace#1' ? previous.then(() => answer(read, 'github_get_pr_info', 'old'))
        : answer(read, 'notion_misc', 'new')
    } })
    resetRouterForTests(path('trace#1'))
    const view = render(html`<${route} />`)
    await waitFor(() => expect(turns).toEqual(['trace#1']))
    act(() => resetRouterForTests(path('trace#2')))
    await view.findByRole('article', { name: 'art · Notion · misc' })
    await act(async () => { finish(); await previous })
    expect(turns).toEqual(['trace#1', 'trace#2'])
    expect(view.getAllByRole('article').map(row => row.getAttribute('aria-label'))).toEqual(['art · Notion · misc'])
  })

  it('never treats recent or period results as the calls of a particular turn', async () => {
    network()
    resetRouterForTests(connectorTimelinePath({
      kind: 'turn', keeper: 'studio', turnRef: 'trace#4', from: 100, until: 320,
    }))
    const view = render(html`<${route} />`)
    await view.findByText(/조회 실패 또는 일부 기록/)
    expect(view.queryByText('#1 · studio revision')).toBeNull()
  })

  it('looks up first connections only for the selected Keeper and retires results on switch', async () => {
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper: new Map() }))
    const catalog = vi.fn((url: URL) => Response.json({ keeper: url.searchParams.get('keeper'), providers: url.searchParams.get('keeper') === 'art'
      ? [{ provider: 'slack', provider_label: 'Slack', attached: false }]
      : [{ provider: 'googledrive', provider_label: 'Google Drive', attached: false }] }))
    network({ catalog })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: '연결 추가' }))
    const search = await view.findByRole('searchbox', { name: '연결 검색' }, { timeout: 5000 })
    fireEvent.click(view.getByRole('button', { name: '외부 도구' }))
    fireEvent.change(search, { target: { value: '슬랙' } })
    const keeper = view.getByRole('combobox', { name: '외부 도구를 사용할 Keeper' })
    expect(catalog).not.toHaveBeenCalled()
    fireEvent.change(keeper, { target: { value: 'art' } })
    const slack = await view.findByRole('link', { name: 'Slack 설정' })
    expect(slack.getAttribute('href')).toBe('#/keepers/art/config?section=oauth&provider=slack')
    fireEvent.change(keeper, { target: { value: 'studio' } })
    expect(view.queryByRole('link', { name: 'Slack 설정' })).toBeNull()
    fireEvent.change(search, { target: { value: 'Google Drive' } })
    expect((await view.findByRole('link', { name: 'Google Drive 설정' })).getAttribute('href'))
      .toBe('#/keepers/studio/config?section=oauth&provider=googledrive')
    expect(catalog.mock.calls.map(([url]) => url.searchParams.get('keeper'))).toEqual(['art', 'studio'])
    const destination = view.getByRole('link', { name: 'Google Drive 설정' }).getAttribute('href')!.slice(1)
    view.unmount()
    resetRouterForTests(destination)
    const { KeeperConfigTab } = await import('./keeper-config-tab')
    const settings = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="studio" ownership=${operator} onMutated=${vi.fn()} />`)
    await settings.findByRole('button', { name: 'Google Drive 연결' })
    expect(settings.getAllByRole('group', { name: 'Google Drive' })).toHaveLength(1)
  })

  it('closes a linked add dialog without clearing the underlying service or reopening on refresh', async () => {
    network()
    const path = '/keepers?view=connectors&service=github&keeper=studio'
    resetRouterForTests(path + '&setup=add')
    const view = render(html`<${route} />`)
    const search = await view.findByRole('searchbox', { name: '연결 검색' }, { timeout: 5000 })
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(view.queryByRole('dialog')).toBeNull()
    expect(currentRoute.peek().query).toEqual({ view: 'connectors', service: 'github', keeper: 'studio' })
    expect(window.location.hash).toBe('#' + path)
    await view.findByText('#1 · studio revision')
    expect(view.queryByText('#1 · art revision')).toBeNull()
  })

  it('returns to the same service when going back from a chosen setup screen', async () => {
    network()
    const path = '/keepers?view=connectors&service=github'
    resetRouterForTests(path + '&setup=add')
    const view = render(html`<${route} />`)
    const trigger = await view.findByRole('link', { name: /GitHub · Gitea/ }, { timeout: 5000 })
    const replace = vi.spyOn(window.history, 'replaceState')
    try {
      fireEvent.click(trigger)
      expect(String(replace.mock.calls[0]?.[2])).toMatch(/#\/keepers\?view=connectors&service=github$/)
      expect(currentRoute.peek().query).toMatchObject({ triggers: 'wizard', choice: 'wh-github' })
    } finally {
      replace.mockRestore()
    }
  })

  it('keeps the timeline readable without offering setup in a shared read-only session', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    network({ activity: () => activityPage([hook]) })
    resetRouterForTests(records + '&setup=add')
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    expect(view.queryByRole('dialog')).toBeNull()
    expect(view.queryByRole('button', { name: '연결 추가' })).toBeNull()
  })

  it('interleaves channel-only Keepers, webhooks without an owner and tools without inspecting private rows', async () => {
    const activity = vi.fn(() => activityPage([
      { ...incoming, id: 'd'.repeat(64), ts: 390, keeper: 'private', label: 'off-limits' },
      incoming, hook,
      { ...incoming, id: 'c'.repeat(64), ts: 150, keeper: 'art', service: 'discord',
        kind: 'reply', state: 'unconfirmed', label: 'graphics' },
    ]))
    const { calls, originals } = network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    await view.findByText('HTTP 202')
    const order = () => Array.from(view.container.querySelectorAll('.ct-row'), el => el.getAttribute('data-flow'))
    expect(order()).toEqual(['in', 'tool', 'out', 'tool', 'out', 'tool'])
    expect(Array.from(view.container.querySelectorAll('.ct-services [data-provider]'), el => el.getAttribute('data-provider')))
      .toEqual(['slack', 'github', 'webhook', 'notion', 'discord'])
    expect(view.container.textContent).not.toContain('off-limits')
    expect(view.getByText('전송 미확인')).toBeTruthy()
    expect(calls).not.toContain('unattached')
    fireEvent.click(view.getByRole('button', { name: '수신' }))
    await waitFor(() => expect(order()).toEqual(['in']))
    fireEvent.click(view.getByRole('button', { name: 'unattached Keeper만 보기' }))
    fireEvent.click(view.getByRole('button', { name: '전체 활동' }))
    await waitFor(() => expect(order()).toEqual(['in']))
    fireEvent.click(view.getByRole('button', { name: '필터 초기화' }))
    fireEvent.click(view.getByRole('button', { name: '발신' }))
    await waitFor(() => expect(order()).toEqual(['out', 'out']))
    fireEvent.click(view.getByRole('button', { name: 'Webhook만 보기' }))
    await waitFor(() => expect(order()).toEqual(['out']))
    expect(view.getByText('HTTP 202')).toBeTruthy()
    expect(activity).toHaveBeenCalledTimes(1)
    expect(originals.sort()).toEqual(['art', 'studio'])
  })

  it('distinguishes an admitted bot request from the replies linked to it', async () => {
    const shown = { status: 'shown', author: 'Partner', author_id: 'U1', text: '확인 부탁해요',
      truncated: false, writer: 'sender' }
    const received = (letter: string, ts: number, outcomes: unknown) => ({
      ...incoming, id: letter.repeat(64), ts, message: { ...shown, bot_thread_replies: outcomes },
    })
    network({ activity: () => activityPage([
      received('a', 350, []), received('b', 340, ['not_sent']), received('c', 330, ['confirmed']),
      received('d', 320, undefined), { ...received('e', 310, []), service: 'discord' },
      received('f', 300, ['unknown']), received('1', 290, ['unconfirmed', 'confirmed']),
    ]) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const summary = await view.findByText('스레드 첫 봇 요청 접수 · 답장 발송 여부 미확인')
    const hint = summary.closest('details')!
    expect(hint.open).toBe(false)
    fireEvent.click(summary)
    expect(hint.open).toBe(true)
    expect(within(hint).getByText(/봇이 새 스레드/)).toBeTruthy()
    expect(view.getByText('스레드 첫 봇 요청 접수 · 발신 안 됨')).toBeTruthy()
    expect(view.getByText('스레드 첫 봇 요청 접수 · 전송 확인')).toBeTruthy()
    const mixed = view.getByText('스레드 첫 봇 요청 접수 · 연결된 답장 기록 2건')
    fireEvent.click(mixed)
    expect(within(mixed.closest('details')!).getByText('전송 미확인 1건 · 전송 확인 1건')).toBeTruthy()
    expect(view.getAllByText(/^스레드 첫 봇 요청 접수/)).toHaveLength(4)
  })

  it('keeps pre-admission checks apart from receipts and refreshes only the visible operator app', async () => {
    let stage: 'waiting' | 'received' | 'reopened' = 'waiting'
    const failure = { keeper: 'unattached', reason: 'deadline', failed_at: 348, received_at: null }
    network({ activity: () => stage === 'reopened' ? activityPage([incoming]) : Response.json({
      schema: 'masc.external_activity.v1', next: null, entries: stage === 'waiting' ? [] : [incoming],
      slack_mention_checks: [
        { ...failure, received_at: stage === 'waiting' ? null : incoming.ts },
        { ...failure, keeper: 'studio', reason: 'lookup_refused' },
        { ...failure, keeper: 'private' }, { ...failure, keeper: 'unknown' },
        { ...failure, reason: 'untrusted detail' }, { ...failure, failed_at: -1 },
      ],
    }) })
    resetRouterForTests(connectorTimelinePath({ kind: 'service', service: 'slack', keeper: 'unattached' }))
    const view = render(html`<${route} />`)
    const open = await view.findByText('Slack 멘션 · 채널 확인 실패')
    fireEvent.click(open)
    const check = within(open.closest('details')!)
    const link = check.getByRole('link', { name: 'Slack 봇 설정' })
    expect(link.getAttribute('href')).toBe('#' + keeperSlackBotPath('unattached'))
    expect(check.getByText(/채널 확인 시간이 초과/)).toBeTruthy()
    expect(check.queryByText('studio')).toBeNull()
    expect(view.container.querySelectorAll('article[data-flow="in"]')).toHaveLength(0)
    const refresh = async () => {
      const button = view.getByRole('button', { name: '새로고침' }) as HTMLButtonElement
      await waitFor(() => expect(button.disabled).toBe(false))
      fireEvent.click(button)
    }
    stage = 'received'
    fireEvent.click(check.getByRole('button', { name: '수발신 새로고침' }))
    const recovered = await view.findByText('Slack 멘션 · 재접수 확인')
    expect(recovered.closest('details')!.open).toBe(true)
    expect(within(recovered.closest('details')!).getByText(/같은 멘션 접수/)).toBeTruthy()
    expect(view.queryByRole('button', { name: '수발신 새로고침' })).toBeNull()
    expect(view.getAllByText('#product-reviews')).toHaveLength(1)
    stage = 'reopened'
    await refresh()
    await view.findByText('#product-reviews')
    expect(view.queryByText(/^Slack 멘션 ·/)).toBeNull()
  })

  it('ignores out-of-roster and private observations even in the unfiltered workspace', async () => {
    network({ activity: () => Response.json({
      schema: 'masc.external_activity.v1', entries: [incoming], next: null,
      slack_mention_checks: ['private', 'unknown', 'removed'].map(keeper =>
        ({ keeper, reason: 'deadline', failed_at: 348, received_at: null })),
    }) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    expect(view.queryByText(/^Slack 멘션 ·/)).toBeNull()
  })

  it('explains a skipped bot mention even when the first request is on another page', async () => {
    network({ activity: () => activityPage([{ ...incoming, bot_thread_reserved: '1710000000.000762' }]) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const skipped = (await view.findByText('1710000000.000762')).closest('details')!
    fireEvent.click(skipped.querySelector('summary')!)
    expect(skipped.open).toBe(true)
    expect(within(skipped).getByText(/새 작업은 시작하지 않았습니다/)).toBeTruthy()
    expect(within(skipped).getByText(/봇이 새 스레드/)).toBeTruthy()
    expect(view.queryByText('본문을 남기지 않은 기록')).toBeNull()
    expect(view.queryByText(/^스레드 첫 봇 요청 접수/)).toBeNull()
  })

  it('lists the files of an inbound message beside what was written', async () => {
    const shown = { status: 'shown', author: 'Mina', author_id: 'U1', text: '', truncated: false, writer: 'sender',
      attachments: [{ name: null, media_type: 'image/png', bytes: 68 }] }
    const activity = vi.fn(() => activityPage([{ ...incoming, message: shown }]))
    network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const chip = await view.findByText('이름 없는 파일')
    const row = chip.closest('article')!
    expect(row.querySelector('.ct-message')?.textContent?.trim()).toBe('Mina')
    expect(Array.from(row.querySelectorAll('.ct-file'), node => node.textContent?.replaceAll(/\s+/g, ' ').trim()))
      .toEqual(['이름 없는 파일 68 B'])
  })

  it('shows what the sender said under its row and says so when it cannot', async () => {
    const shown = { status: 'shown', author: 'Mina', author_id: 'U1', text: '<b>시안</b> 확인 부탁해요', truncated: true,
      writer: 'sender' }
    const activity = vi.fn(() => activityPage([
      { ...incoming, message: shown },
      { ...incoming, id: 'b'.repeat(64), ts: 340, message: { ...shown, text: '', truncated: false } },
      { ...incoming, id: 'c'.repeat(64), ts: 330, message: { status: 'missing' } },
      { ...incoming, id: 'd'.repeat(64), ts: 320, message: { status: 'withheld' } },
      { ...incoming, id: 'e'.repeat(64), ts: 310 },
    ]))
    network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const text = await view.findByText('<b>시안</b> 확인 부탁해요…')
    const line = (article: Element) => article.querySelector('.ct-message')?.textContent?.replaceAll(/\s+/g, ' ').trim()
    expect(line(text.closest('article')!)).toBe('Mina <b>시안</b> 확인 부탁해요…')
    expect(Array.from(view.container.querySelectorAll('.ct-row[data-flow="in"]'), line)).toEqual([
      'Mina <b>시안</b> 확인 부탁해요…', 'Mina 본문 없음', '원본 기록 없음', '미리보기 없음', '본문을 남기지 않은 기록',
    ])
  })

  it('shows what a Keeper sent under its outgoing row, with the files a post sent', async () => {
    const shown = { status: 'shown', author: null, author_id: null, text: '악보와 그림이에요', truncated: false,
      writer: 'keeper' }
    const file = (name: string, bytes: number) => ({ name, media_type: 'image/png', bytes })
    const post = { ...incoming, kind: 'post', state: 'confirmed', service: 'discord' }
    const activity = vi.fn(() => activityPage([
      { ...post, message: { ...shown, attachments: [file('a.png', 68), file('b.png', 2048), file('c.png', 1),
        file('d.png', 1), file('e.png', 1), file('f.png', 1)] } },
      { ...post, id: 'b'.repeat(64), ts: 340, message: { ...shown, text: '', attachments: [file('only.png', 10)] } },
      { ...post, id: 'c'.repeat(64), ts: 330, kind: 'reply', message: { ...shown, text: '답이에요' } },
      { ...post, id: 'd'.repeat(64), ts: 320, kind: 'reply', message: { status: 'missing' } },
      { ...post, id: 'e'.repeat(64), ts: 310, kind: 'reply', message: { ...shown, text: '제가 대신 답해요', writer: 'operator' } },
    ]))
    network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('악보와 그림이에요')
    const flat = (node: Element | null | undefined) => node?.textContent?.replaceAll(/\s+/g, ' ').trim()
    const rows = Array.from(view.container.querySelectorAll('.ct-row[data-flow="out"]'))
    expect(rows.map(row => flat(row.querySelector('.ct-message')))).toEqual([
      'unattached 악보와 그림이에요', 'unattached', 'unattached 답이에요', '원본 기록 없음', '운영자 제가 대신 답해요',
    ])
    expect(rows.map(row => Array.from(row.querySelectorAll('.ct-file'), flat))).toEqual([
      ['a.png 68 B', 'b.png 2.0 KB', 'c.png 1 B', 'd.png 1 B', '외 2개'], ['only.png 10 B'], [], [], [],
    ])
    expect(rows[0]?.querySelector('.ct-files')?.getAttribute('aria-label')).toBe('첨부 파일 6개')
  })

  it('separates matching channel names by recorded workspace while leaving unscoped rows searchable', async () => {
    const activity = vi.fn(() => activityPage([
      { ...incoming, tenant_id: 'T1' },
      { ...incoming, id: 'b'.repeat(64), tenant_id: 'T2' },
      { ...incoming, id: 'c'.repeat(64) },
    ]))
    network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const search = await view.findByRole('searchbox', { name: /Keeper, 서비스/ })
    await view.findByText('T2')
    fireEvent.change(search, { target: { value: 'T2' } })
    await waitFor(() => expect(view.getAllByText('#product-reviews')).toHaveLength(1))
    expect(view.getByText('T2').closest('article')).toBe(view.getByText('#product-reviews').closest('article'))
    fireEvent.change(search, { target: { value: 'product-reviews' } })
    await waitFor(() => expect(view.getAllByText('#product-reviews')).toHaveLength(3))
    expect(activity).toHaveBeenCalledTimes(1)
  })

  it('narrows loaded receipts by local hour and restores other hours without another read', async () => {
    const activity = vi.fn(() => activityPage([
      { ...hook, ts: new Date(2026, 11, 13, 13, 40).getTime() / 1000 },
      { ...incoming, ts: new Date(2026, 11, 13, 0, 5).getTime() / 1000 },
    ]))
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const overview = await view.findByRole('button', { name: '시간대별 활동 열기' })
    fireEvent.click(overview)
    fireEvent.click(view.getByRole('button', { name: /^00:00–00:59/ }))
    await waitFor(() => expect(view.queryByText('HTTP 202')).toBeNull())
    expect(view.getByText('#product-reviews')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: /^13:00–13:59/ }))
    await view.findByText('HTTP 202')
    expect(view.queryByText('#product-reviews')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '모든 시간' }))
    await view.findByText('#product-reviews')
    fireEvent.click(view.getByRole('button', { name: '완료' }))
    expect(document.activeElement).toBe(overview)
    expect(activity).toHaveBeenCalledTimes(1)
  })

  it('picks exact scopes together and opens only the result requested from the compact list', async () => {
    const activity = vi.fn(() => activityPage([
      { ...incoming, tenant_id: 'T1' },
      { ...incoming, id: 'c'.repeat(64), tenant_id: 'T10' }, hook,
    ]))
    let release!: () => void
    const hold = new Promise<void>(resolve => { release = resolve })
    const { originals } = network({ activity, hold })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const click = (name: string) => fireEvent.click(view.getByRole('button', { name }))
    await view.findByText('T10')
    click('목록')
    click('Slack · T1 범위만 보기')
    await waitFor(() => expect(view.queryByText('T10')).toBeNull())
    fireEvent.click(view.getByRole('button', { name: /^범위/ }))
    click('웹훅 설치 · builds')
    click('완료')
    await view.findByText('HTTP 202')
    expect(view.getAllByRole('article')).toHaveLength(2)
    click('필터 초기화')
    await act(async () => { release() })
    await view.findByText('현재 꺼짐')
    expect(originals).toEqual([])
    fireEvent.click(view.getAllByRole('button', { name: '결과 보기' })[0]!)
    await view.findByText('#1 · studio revision')
    expect(originals).toEqual(['studio'])
    click('결과 닫기')
    expect(view.queryByText('#1 · studio revision')).toBeNull()
    expect(activity).toHaveBeenCalledTimes(1)
  })

  it.each(['patch', undefined])('can remove just the Keeper restriction from a saved patch view (%s)', async flow => {
    const key = timelinePreferenceKey(authSession.value)!
    const scopes = [activityScope('patch', 'audio').key]
    window.localStorage.setItem(key, JSON.stringify({
      compact: false, webhooks: 'all', filters: { keepers: ['studio', 'art'], flow, scopes },
    }))
    const patchbay = vi.fn(() => Response.json({ data: { patchbay: {
      refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
      patches: ['audio', 'site'].map(id => ({
        id, name: id, cables: [{ id: 'send', lastFiredAt: 375,
          fromJack: 'domain:tasks.out.task_done', toJack: 'keeper:studio.in.inbox' }],
      })),
    } } }))
    network({ patchbay })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const clear = () => view.queryByRole('button', { name: 'Keeper 필터 해제' })
    await waitFor(() => expect(clear()).not.toBeNull())
    expect(view.queryByRole('article')).toBeNull()
    const search = view.getByRole('searchbox', { name: /Keeper, 서비스/ })
    fireEvent.change(search, { target: { value: 'site' } })
    await waitFor(() => expect(clear()).toBeNull())
    fireEvent.change(search, { target: { value: 'audio' } })
    fireEvent.click(await view.findByRole('button', { name: 'Keeper 필터 해제' }))
    await view.findByRole('link', { name: 'audio 패치 열기' })
    expect(view.getAllByRole('article')).toHaveLength(1)
    const saved = JSON.parse(window.localStorage.getItem(key)!).filters
    expect(saved.keepers).toEqual([])
    expect(saved.scopes).toEqual(scopes)
    expect(saved.flow).toBe(flow)
    expect(patchbay).toHaveBeenCalledTimes(1)
  })

  it('reveals hidden patches on a Keeper link without returning to or replacing the saved view', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const saved = { compact: false, webhooks: 'all', filters: { services: ['slack'], flow: 'in' } }
    window.localStorage.setItem(key, JSON.stringify(saved))
    network({
      roster: [{ name: 'unattached', ownership: operator }],
      activity: () => activityPage([incoming]),
      patchbay: () => Response.json({ data: { patchbay: {
        refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
        patches: [{ id: 'audio', name: '방송', cables: [{ id: 'send', lastFiredAt: 375,
          fromJack: 'domain:tasks.out.task_done', toJack: 'keeper:studio.in.inbox' }] }],
      } } }),
    })
    resetRouterForTests(connectorTimelinePath({ kind: 'tools', keeper: 'studio' }))
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: '전체 활동' }))
    fireEvent.click(await view.findByRole('button', { name: 'Keeper 필터 해제' }))
    await view.findByRole('link', { name: 'audio 패치 열기' })
    expect(JSON.parse(window.localStorage.getItem(key)!)).toEqual(saved)
    fireEvent.click(view.getByRole('button', { name: '내 보기로' }))
    await view.findByText('#product-reviews')
    expect(view.queryByRole('link', { name: 'audio 패치 열기' })).toBeNull()
  })

  it('hides patch records by the saved choice, keeps other records, and shows them on a patch link', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    network({
      activity: () => activityPage([incoming]),
      patchbay: () => Response.json({ data: { patchbay: {
        refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
        patches: [{ id: 'audio', name: '방송', cables: [{ id: 'send', lastFiredAt: 375,
          fromJack: 'domain:tasks.out.task_done', toJack: 'keeper:studio.in.inbox', passage: null }] }],
      } } }),
    })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByRole('link', { name: 'audio 패치 열기' })
    fireEvent.change(view.getByRole('combobox', { name: 'Patchbay 표시' }), { target: { value: 'hidden' } })
    await waitFor(() => expect(view.queryByRole('link', { name: 'audio 패치 열기' })).toBeNull())
    view.getByText('#product-reviews')
    expect(JSON.parse(window.localStorage.getItem(key)!).patches).toBe('hidden')
    fireEvent.click(view.getByRole('button', { name: '패치' }))
    fireEvent.click(await view.findByRole('button', { name: 'Patchbay 모두로 변경' }))
    await view.findByRole('link', { name: 'audio 패치 열기' })
    expect(JSON.parse(window.localStorage.getItem(key)!).patches).toBe('all')
    view.unmount()

    // Selecting Patchbay by service rather than by flow still names the cause.
    window.localStorage.setItem(key, JSON.stringify({
      compact: false, webhooks: 'all', patches: 'hidden', filters: { services: ['patchbay'] },
    }))
    resetRouterForTests(records)
    const byService = render(html`<${route} />`)
    fireEvent.click(await byService.findByRole('button', { name: 'Patchbay 모두로 변경' }))
    await byService.findByRole('link', { name: 'audio 패치 열기' })
    byService.unmount()

    // A Keeper filter sets patch rows aside too. Hidden, they still name the cause.
    window.localStorage.setItem(key, JSON.stringify({
      compact: false, webhooks: 'all', patches: 'hidden', filters: { keepers: ['studio'], flow: 'patch' },
    }))
    resetRouterForTests(records)
    const byKeeper = render(html`<${route} />`)
    fireEvent.click(await byKeeper.findByRole('button', { name: 'Patchbay 모두로 변경' }))
    await byKeeper.findByRole('button', { name: 'Keeper 필터 해제' })
    byKeeper.unmount()

    window.localStorage.setItem(key, JSON.stringify({ compact: false, webhooks: 'all', patches: 'hidden', filters: {} }))
    resetRouterForTests(connectorTimelinePath({ kind: 'patch', id: 'audio' }))
    const linked = render(html`<${route} />`)
    await linked.findByRole('link', { name: 'audio 패치 열기' })
    linked.getByText('이 링크를 보는 동안 Patchbay를 모두 표시합니다.')
  })

  it('leaves out withdrawn or all questions by the saved choice, and still opens the ones that wait', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const asks = [ask, { ...ask, askId: 'ask02', taskId: 'team:42', questions: [{ ...question, header: '숙소' }],
      resolution: { __typename: 'KeeperAskWithdrawn', reason: '여행을 미뤘습니다', withdrawnAt: 500 } }]
    network({
      activity: () => activityPage([incoming]),
      extra: url => url.searchParams.get('operationName') === 'ConnectorQuestionsQuery' ? asksResponse(...asks) : undefined,
    })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    // The reason is on the line itself, before the record is opened.
    const reason = await view.findByText('여행을 미뤘습니다')
    expect(reason.closest('details')).toBeNull()
    const choose = (value: string) =>
      fireEvent.change(view.getByRole('combobox', { name: 'AskUser 표시' }), { target: { value } })

    choose('unwithdrawn')
    await waitFor(() => expect(view.queryByText('여행을 미뤘습니다')).toBeNull())
    view.getByRole('button', { name: '답변 보내기' })
    view.getByText('#product-reviews')

    choose('hidden')
    await waitFor(() => expect(view.queryByRole('button', { name: '답변 보내기' })).toBeNull())
    view.getByText('#product-reviews')
    expect(JSON.parse(window.localStorage.getItem(key)!).asks).toBe('hidden')
    fireEvent.click(view.getByRole('button', { name: /응답 대기 1/ }))
    await view.findByRole('button', { name: '답변 보내기' })
    fireEvent.click(view.getByRole('button', { name: /이전 보기/ }))
    await waitFor(() => expect(view.queryByRole('button', { name: '답변 보내기' })).toBeNull())

    fireEvent.change(view.getByRole('combobox', { name: '활동 상태' }), { target: { value: 'withdrawn' } })
    fireEvent.click(await view.findByRole('button', { name: 'AskUser 모두로 변경' }))
    await view.findByText('여행을 미뤘습니다')
    expect(JSON.parse(window.localStorage.getItem(key)!).asks).toBe('all')

    // A Task link shows its questions whatever is saved, and says so.
    choose('hidden')
    view.unmount()
    resetRouterForTests(connectorTimelinePath({ kind: 'task', id: 'team:42' }))
    const linked = render(html`<${route} />`)
    await linked.findByText('여행을 미뤘습니다')
    linked.getByText('이 링크를 보는 동안 AskUser를 모두 표시합니다.')
  })

  it('hides untemplated tool calls by the saved choice, explains hidden matches, and reveals them on a tools link', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    network({ activity: () => activityPage([incoming]) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · art revision')
    expect(view.getByRole('article', { name: 'art · Notion · misc' })).toBeTruthy()
    const select = view.getByRole('combobox', { name: '원문 전용 호출 표시' }) as HTMLSelectElement
    fireEvent.change(select, { target: { value: 'hidden' } })
    await waitFor(() => expect(view.queryByRole('article', { name: 'art · Notion · misc' })).toBeNull())
    expect(view.getByText('#1 · art revision')).toBeTruthy()
    expect(view.getByText('#product-reviews')).toBeTruthy()
    expect(select.options[1]?.textContent).toBe('원문 전용 숨김 · 1건')
    expect(JSON.parse(window.localStorage.getItem(key)!).rawTools).toBe('hidden')

    // Filtering to Notion names the hidden untemplated call and offers a one-click restore.
    fireEvent.click(view.getByRole('button', { name: '서비스' }))
    fireEvent.click(view.getByRole('button', { name: 'Notion' }))
    fireEvent.click(view.getByRole('button', { name: '완료' }))
    fireEvent.click(await view.findByRole('button', { name: '원문 전용 모두로 변경' }))
    await view.findByRole('article', { name: 'art · Notion · misc' })
    expect(JSON.parse(window.localStorage.getItem(key)!).rawTools).toBe('all')
    view.unmount()

    // Direct tools link reveals untemplated calls without overwriting saved preference.
    const saved = { compact: false, webhooks: 'all', patches: 'all', rawTools: 'hidden', filters: {} }
    window.localStorage.setItem(key, JSON.stringify(saved))
    resetRouterForTests(connectorTimelinePath({ kind: 'tools', keeper: 'art' }))
    const linked = render(html`<${route} />`)
    await linked.findByRole('article', { name: 'art · Notion · misc' })
    linked.getByText('이 링크를 보는 동안 원문 전용 호출을 모두 표시합니다.')
    expect(JSON.parse(window.localStorage.getItem(key)!)).toEqual(saved)
  })

  it('reads passage history on demand for the exact saved cable and separates a read error from an empty log', async () => {
    const fromJack = 'domain:tasks.out.task_done'
    const toJack = 'keeper:art.in.inbox'
    const reads: Record<string, unknown>[] = []
    let finish!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { finish = resolve })
    const snapshot = () => Response.json({ data: { patchbay: {
      refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: 100, unreadableLineCount: 2 },
      patches: ['site', 'radio'].map(id => ({ id, name: id,
        cables: [{ id: 'send', fromJack, toJack, lastFiredAt: 375, passage: null }] })),
    } } })
    const patchbay = vi.fn<() => Response | Promise<Response>>().mockReturnValueOnce(snapshot()).mockReturnValue(pending)
    network({ patchbay, extra: (url, init) => {
      const query = parseGraphqlRequest(url, init)
      if (query?.op !== 'PatchbayCablePassagesQuery') return
      reads.push(query.vars)
      if (query.vars.patchId === 'radio') return Response.json({ data: { patchbayCablePassages: {
        __typename: 'PatchbayCablePassageLinesUnreadable', detail: '원장 확인 필요',
      } } })
      return Response.json({ data: { patchbayCablePassages: {
        __typename: 'PatchbayCablePassageLines', total: 1, unreadQueues: [], waiting: null, pinnedKeeperReadable: false,
        currentCursor: 'first', nextCursor: null,
        newest: [{ at: 375, subjectKey: '완료 알림', keeperName: 'art', outcome: 'DELIVERED',
          channelId: null, undelivered: null, refusalDetail: null, inQueue: true,
          eventRef: 'event-one', verificationId: null, turnHistory: null }],
      } } })
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const open = await view.findByRole('button', { name: 'site · send · 마지막 신호 · 통과 기록' })
    expect(reads).toHaveLength(0)
    fireEvent.click(open)
    const log = await view.findByRole('region', { name: '이 케이블의 통과 기록' }, { timeout: 5000 })
    await within(log).findByText('완료 알림')
    expect(within(log).getByText(/읽지 못한 줄 2개/)).toBeTruthy()
    expect(reads).toEqual([expect.objectContaining({ patchId: 'site', cableId: 'send', fromJack, toJack })])
    const refresh = view.getByRole('button', { name: '새로고침' }) as HTMLButtonElement
    await waitFor(() => expect(refresh.disabled).toBe(false))
    fireEvent.click(refresh)
    await waitFor(() => expect(patchbay).toHaveBeenCalledTimes(2))
    expect(log.isConnected).toBe(true)
    await act(async () => finish(snapshot()))
    await waitFor(() => expect(refresh.disabled).toBe(false))
    expect(view.getByRole('region', { name: '이 케이블의 통과 기록' })).toBe(log)
    expect(reads).toHaveLength(1)
    fireEvent.click(open)
    expect(view.queryByRole('region', { name: '이 케이블의 통과 기록' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'radio · send · 마지막 신호 · 통과 기록' }))
    await view.findByText(/원장 확인 필요/)
    expect(view.queryByText('완료 알림')).toBeNull()
    expect(reads.at(-1)).toMatchObject({ patchId: 'radio', cableId: 'send', fromJack, toJack })
  })

  it('interleaves the latest signal and the undelivered events per patch without reusing local cable IDs', async () => {
    const cable = (lastFiredAt: number | null, toJack: string, passage: unknown = null) => ({
      id: 'send', lastFiredAt, fromJack: 'domain:tasks.out.task_done', toJack, passage,
    })
    const refused = { undelivered: [{ reason: 'RECEIVER_REFUSED', count: 2, lastAt: 335 }], waiting: null }
    const patchbay = vi.fn(() => Response.json({ data: { patchbay: {
      refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
      patches: [
        { id: 'site', name: '전시 안내', cables: [cable(375, 'keeper:art.in.inbox', refused)] },
        { id: 'audio', name: '방송', cables: [cable(245, 'keeper:studio.in.inbox')] },
        { id: 'silent', name: '아직 없음', cables: [cable(null, 'keeper:studio.in.inbox')] },
      ],
    } } }))
    network({ activity: () => activityPage([incoming, hook]), patchbay })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const article = (text: string) => view.getByText(text).closest('article')
    await view.findByText('받는 쪽이 거절함 · 2건')
    await view.findByText('#1 · studio revision')
    const refusedRow = article('받는 쪽이 거절함 · 2건')
    expect(view.getByRole('button', { name: '전시 안내 · send · 받는 쪽이 거절함 · 2건 · 통과 기록' }).closest('article')).toBe(refusedRow)
    expect(view.getByRole('button', { name: '전시 안내 · send · 마지막 신호 · 통과 기록' }).closest('article')).not.toBe(refusedRow)
    expect(refusedRow?.textContent).toContain('전시 안내')
    expect(refusedRow?.textContent).toContain('keeper:art.in.inbox')
    expect(article('keeper:studio.in.inbox')?.textContent).toContain('방송')
    expect(view.queryByText('아직 없음')).toBeNull()
    const list = () => view.getAllByRole('article')
    expect(list()[0]?.textContent).toContain('마지막 신호')
    expect(list()[0]?.textContent).toContain('keeper:art.in.inbox')
    expect(list()[1]).toBe(article('#product-reviews'))
    expect(list()[2]).toBe(refusedRow)
    fireEvent.click(view.getByRole('button', { name: '패치' }))
    await waitFor(() => expect(list()).toHaveLength(3))
    expect(view.getByRole('link', { name: 'audio 패치 열기' }).getAttribute('href')).toBe('#/lanes?view=patchbay&patch=audio')
    fireEvent.click(view.getByRole('button', { name: '패치 · audio 범위만 보기' }))
    await waitFor(() => expect(list()).toHaveLength(1))
    expect(patchbay).toHaveBeenCalledTimes(1)
  })

  it('can remove one of two identically named scopes and filter a cable\'s rows by state and text', async () => {
    const patchbay = vi.fn(() => Response.json({ data: { patchbay: {
      refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
      patches: [{ id: 'builds', name: '배포', cables: [{
        id: 'send', lastFiredAt: 335, fromJack: 'domain:tasks.out.task_done', toJack: 'keeper:studio.in.inbox',
        passage: {
          undelivered: [{ reason: 'RECEIVER_REFUSED', count: 1, lastAt: 335 }],
          waiting: { rowCount: 2, oldestAt: 335 },
        },
      }] }],
    } } }))
    network({ roster: [], activity: () => activityPage([hook]), patchbay })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    await view.findByText('받는 쪽이 거절함 · 1건')
    const click = (name: string) => fireEvent.click(view.getByRole('button', { name }))
    click('범위')
    click('패치 · builds')
    click('웹훅 설치 · builds')
    click('완료')
    expect(view.getByRole('button', { name: '패치 · builds 필터 해제' }).textContent).toContain('패치')
    click('웹훅 설치 · builds 필터 해제')
    await waitFor(() => expect(view.queryByText('HTTP 202')).toBeNull())
    expect(view.getAllByRole('article')).toHaveLength(3)
    fireEvent.click(view.getAllByRole('button', { name: 'Patchbay만 보기' })[0]!)
    const status = view.getByRole('combobox', { name: '활동 상태' })
    fireEvent.change(status, { target: { value: 'pending' } })
    await waitFor(() => expect(view.getAllByRole('article')).toHaveLength(1))
    expect(view.queryByRole('combobox', { name: '작업' })).toBeNull()
    expect(view.getByText('대기열에 남은 사건 2건').closest('article')?.textContent).toContain('Keeper 대기열에 남음')
    fireEvent.change(status, { target: { value: '' } })
    fireEvent.change(view.getByRole('searchbox', { name: /Keeper, 서비스/ }), { target: { value: '거절' } })
    const refused = await view.findByText('받는 쪽이 거절함 · 1건')
    await waitFor(() => expect(view.getAllByRole('article')).toHaveLength(1))
    expect(refused.closest('article')?.textContent).toContain('전하지 않음')
    expect(patchbay).toHaveBeenCalledTimes(1)
  })

  it('finds patch scopes beyond the first group and does not suggest paging messages for a missing patch status', async () => {
    network({ roster: [], activity: () => activityPage([hook], hook.id),
      patchbay: () => Response.json({ data: { patchbay: {
        refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
        patches: Array.from({ length: 80 }, (_, i) => ({
          id: 'show-' + i, name: 'show-' + i,
          cables: [{ id: 'red', lastFiredAt: i + 5, fromJack: 'domain:tasks.out.task_done', toJack: 'keeper:studio.in.inbox' }],
        })),
      } } }) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    fireEvent.click(view.getByRole('button', { name: '범위' }))
    await view.findByRole('button', { name: /패치 더 보기/ })
    fireEvent.change(view.getByRole('searchbox', { name: '필터 내 검색' }), { target: { value: 'show-79' } })
    fireEvent.click(view.getByRole('button', { name: '패치 · show-79' }))
    fireEvent.click(view.getByRole('button', { name: '완료' }))
    await waitFor(() => expect(view.getAllByRole('article')).toHaveLength(1))
    fireEvent.change(view.getByRole('combobox', { name: '활동 상태' }), { target: { value: 'attention' } })
    await waitFor(() => expect(view.queryByRole('article')).toBeNull())
    expect(view.container.querySelector('.ct-empty')?.textContent).not.toContain('이전 수발신')
  })

  it('keeps valid cable activity beside a Unix epoch record and a time outside the Date range', async () => {
    network({ roster: [], patchbay: () => Response.json({ data: { patchbay: {
      refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
      patches: [{ id: 'show', name: '진행', cables: [{
        id: 'send', lastFiredAt: 10, fromJack: 'domain:tasks.out.task_done', toJack: 'keeper:studio.in.inbox',
        passage: {
          undelivered: [{ reason: 'RECEIVER_REFUSED', count: 1, lastAt: 0 }],
          waiting: { rowCount: 1, oldestAt: 1e30 },
        },
      }] }],
    } } }) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('받는 쪽이 거절함 · 1건')
    const times = view.getAllByRole('article').map(row => row.querySelector('time')?.getAttribute('datetime'))
    expect(times).toEqual([new Date(10000).toISOString(), new Date(0).toISOString(), null])
    expect(view.getByRole('alert').textContent).toContain('시각')
  })

  it('keeps channel results if patch state fails and retries only the patch read', async () => {
    const activity = vi.fn(() => activityPage([incoming]))
    const patchbay = vi.fn().mockResolvedValueOnce(new Response(null, { status: 503 }))
      .mockResolvedValueOnce(Response.json({ data: { patchbay: {
        refusedPatches: [], passageRecord: { readError: 'unreadable', unreadQueues: [], oldestAt: null, unreadableLineCount: null }, patches: [],
      } } }))
    network({ activity, patchbay })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    const retryPatchBtn = await view.findByRole('button', { name: '패치 다시 불러오기' })
    const patchAlert = view.getByRole('alert')
    expect(patchAlert.contains(retryPatchBtn)).toBe(false)
    fireEvent.click(retryPatchBtn)
    await view.findByText(/패치 통과 기록을 읽지 못했습니다/)
    expect(view.getByText('#product-reviews')).toBeTruthy()
    expect(activity).toHaveBeenCalledTimes(1)
    expect(patchbay).toHaveBeenCalledTimes(2)
  })

  it('opens only the selected installation and binding even when its first receipt is on an older page', async () => {
    const target = { kind: 'webhook', installation: 'show + blue', binding: 'review' } as const
    const activity = vi.fn((url: URL) => url.searchParams.has('before')
      ? activityPage([{ ...hook, id: 'e'.repeat(64), ts: 100, installation: target.installation, label: 'review', http_status: 204 }])
      : activityPage([
          { ...hook, label: 'review', installation: 'other' },
          { ...hook, id: 'd'.repeat(64), ts: 200, label: 'review-2', installation: target.installation },
        ], 'd'.repeat(64)))
    network({ roster: [], activity })
    resetRouterForTests(connectorTimelinePath(target))
    const view = render(html`<${route} />`)
    const more = await view.findByRole('button', { name: '이전 수발신 더 보기' })
    expect(view.queryByRole('article')).toBeNull()
    expect(view.getByRole('button', { name: '웹훅 연결 · show + blue / review 필터 해제' })).toBeTruthy()
    fireEvent.click(more)
    await view.findByText('HTTP 204')
    expect(view.getAllByRole('article')).toHaveLength(1)
    fireEvent.click(view.getByRole('button', { name: '필터 초기화' }))
    await waitFor(() => expect(view.getAllByRole('article')).toHaveLength(3))
    expect(activity).toHaveBeenCalledTimes(2)
    expect(currentRoute.value.query).toEqual({ view: 'connectors', mode: 'records' })
  })

  it('keeps list mode on a link reset without reading tools, and closes expanded rows on the next link', async () => {
    const { originals } = network({
      roster: keepers.slice(0, 2),
      activity: () => activityPage([{ ...hook, installation: 'exhibition', label: 'github-events' }]),
    })
    resetRouterForTests(connectorTimelinePath({ kind: 'webhook', installation: 'exhibition', binding: 'github-events' }))
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    await view.findByText('도구 이력 2/2명 조회')
    fireEvent.click(view.getByRole('button', { name: '목록' }))
    fireEvent.click(view.getByRole('button', { name: '필터 초기화' }))
    await view.findByRole('article', { name: 'art · GitHub · PR 조회' })
    expect(currentRoute.value.query).toEqual({ view: 'connectors', mode: 'records' })
    expect(originals).toEqual([])
    expect(view.getByRole('button', { name: '목록' }).getAttribute('aria-pressed')).toBe('true')

    fireEvent.click(view.getAllByRole('button', { name: '결과 보기' })[0]!)
    await view.findByText('#1 · studio revision')
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'tools', keeper: 'studio' })))
    await view.findByRole('button', { name: '결과 보기' })
    expect(view.queryByText('#1 · studio revision')).toBeNull()
    expect(originals).toEqual(['studio'])
  })

  it.each(['session', 'owners'])('preserves only the display mode when the %s boundary changes for the same account', async boundary => {
    const roster = keepers.slice(0, 2)
    network({ roster })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    fireEvent.click(view.getByRole('button', { name: '목록' }))
    expect(view.queryByText('#1 · studio revision')).toBeNull()
    if (boundary === 'session') {
      act(() => { bumpSessionEpoch() })
    } else {
      roster[1] = { name: 'art', ownership: { kind: 'person', owner_account_id: 'other' } }
      await act(async () => { await loadKeeperRosterSource('listing', 'manual') })
    }
    await view.findByRole('button', { name: '목록', pressed: true })
    await view.findByRole('article', { name: 'studio · GitHub · PR 조회' })
    await waitFor(() => expect(!!view.queryByRole('article', { name: 'art · GitHub · PR 조회' })).toBe(boundary === 'session'))
    expect(view.queryByText('#1 · studio revision')).toBeNull()
  })

  it('restores scoped filters without persisting searches, tool bodies or link targets', async () => {
    const roster = [{ name: 'unattached', ownership: operator }]
    const activity = vi.fn(() => activityPage([{ ...incoming, tenant_id: 'T1' }, hook]))
    network({ roster, activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: 'Slack · T1 범위만 보기' }))
    fireEvent.click(view.getByRole('button', { name: '목록' }))
    fireEvent.click(view.getByRole('button', { name: '최신순' }))
    fireEvent.change(view.getByRole('searchbox', { name: /Keeper, 서비스/ }), { target: { value: 'private text' } })
    fireEvent.change(view.getByRole('combobox', { name: '활동 상태' }), { target: { value: 'succeeded' } })
    const key = timelinePreferenceKey(authSession.value)!
    const stored = window.localStorage.getItem(key)
    expect(stored).not.toContain('private text')
    expect(stored).not.toContain(incoming.label)
    view.unmount()
    const again = render(html`<${route} />`)
    await again.findByText('#product-reviews')
    expect(again.queryByText('HTTP 202')).toBeNull()
    expect(again.getByRole('button', { name: '목록', pressed: true })).toBeTruthy()
    expect(again.getByRole('button', { name: '오래된 순' })).toBeTruthy()
    expect((again.getByRole('combobox', { name: '활동 상태' }) as HTMLSelectElement).value).toBe('succeeded')
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'webhook', installation: 'builds' })))
    await again.findByText('HTTP 202')
    expect(window.localStorage.getItem(key)).toBe(stored)
    fireEvent.click(again.getByRole('button', { name: '내 보기로' }))
    await again.findByText('#product-reviews')
    expect(again.queryByText('HTTP 202')).toBeNull()
    fireEvent.click(again.getByRole('button', { name: '필터 초기화' }))
    again.unmount()
    const reset = render(html`<${route} />`)
    await reset.findByText('HTTP 202')
    expect(reset.getByText('#product-reviews')).toBeTruthy()
    expect(reset.getByRole('button', { name: '최신순' })).toBeTruthy()
  })

  it.each(['account', 'workspace'])('keeps Webhook visibility local to the %s and releases a direct link back to it', async kind => {
    const activity = vi.fn((url: URL) => activityPage(url.searchParams.has('webhooks') ? [incoming] : [incoming, hook]))
    const { calls } = network({ activity, roster: keepers.filter(k => ['studio', 'unattached'].includes(k.name)) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    fireEvent.change(view.getByRole('combobox', { name: '웹훅 표시' }), { target: { value: 'hidden' } })
    await waitFor(() => expect(view.queryByText('HTTP 202')).toBeNull())
    await view.findByText('#product-reviews')
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'webhook', installation: 'builds' })))
    await view.findByText('HTTP 202')
    fireEvent.click(view.getByRole('button', { name: '내 보기로' }))
    await view.findByText('#product-reviews')
    expect(view.queryByText('HTTP 202')).toBeNull()
    expect(calls).toEqual(['studio'])
    view.unmount()
    const restored = render(html`<${route} />`)
    await restored.findByText('#product-reviews')
    expect(restored.queryByText('HTTP 202')).toBeNull()
    expect(activity.mock.calls.at(-1)![0].searchParams.get('webhooks')).toBe('hidden')
    act(() => {
      authSession.value = makeSignedInSession(kind === 'account' ? { accountId: 'other' } : { workspaceId: 'other' })
      bumpSessionEpoch()
    })
    await restored.findByText('HTTP 202')
    expect((restored.getByRole('combobox', { name: '웹훅 표시' }) as HTMLSelectElement).value).toBe('all')
  })

  it('never brings a cleared search back from the in-memory view after a link', async () => {
    const roster = [{ name: 'unattached', ownership: operator }]
    network({ roster, activity: () => activityPage([incoming, hook]) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    const search = () => view.getByRole('searchbox', { name: /Keeper, 서비스/ }) as HTMLInputElement
    fireEvent.change(search(), { target: { value: 'release' } })
    fireEvent.click(view.getByRole('button', { name: '수신' }))
    expect(search().value).toBe('release')
    fireEvent.change(search(), { target: { value: '' } })
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'webhook', installation: 'builds' })))
    await view.findByText('HTTP 202')
    fireEvent.click(view.getByRole('button', { name: '내 보기로' }))
    expect(search().value).toBe('')
    expect(view.getByRole('button', { name: '수신', pressed: true })).toBeTruthy()
    await view.findByText('#product-reviews')
  })

  it.each(['마지막 칩', '내 보기로', '필터 초기화'])('restores Webhook visibility after leaving a direct link via %s', async action => {
    const roster = [{ name: 'unattached', ownership: operator }]
    const activity = vi.fn((url: URL) => activityPage(url.searchParams.has('webhooks') ? [incoming]
      : [incoming, { ...hook, installation: 'exhibition', label: 'github-events' }]))
    network({ roster, activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    fireEvent.click(view.getByRole('button', { name: '수신' }))
    fireEvent.change(view.getByRole('combobox', { name: '웹훅 표시' }), { target: { value: 'hidden' } })
    await view.findByText('#product-reviews')
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'webhook', installation: 'exhibition', binding: 'github-events' })))
    await view.findByText('HTTP 202')
    expect(view.getByText('이 링크를 보는 동안 웹훅을 모두 표시합니다.')).toBeTruthy()
    const name = action === '마지막 칩' ? '웹훅 연결 · exhibition / github-events 필터 해제' : action
    fireEvent.click(view.getByRole('button', { name }))
    expect(currentRoute.value.query).toEqual({ view: 'connectors', mode: 'records' })
    await view.findByText('#product-reviews')
    expect(view.queryByText('HTTP 202')).toBeNull()
    expect((view.getByRole('combobox', { name: '웹훅 표시' }) as HTMLSelectElement).value).toBe('hidden')
    expect(view.getByRole('button', { name: action === '필터 초기화' ? '전체 활동' : '수신', pressed: true })).toBeTruthy()
    expect(activity.mock.calls.at(-1)![0].searchParams.get('webhooks')).toBe('hidden')
  })

  it('recovers an inbound operation that cannot appear under Webhook problems even with no outcome selection', async () => {
    const received = { ...hook, id: 'e'.repeat(64), ts: 310, kind: 'webhook_in', state: 'received', http_status: null }
    const activity = vi.fn((url: URL) => url.searchParams.has('webhooks')
      ? activityPage([incoming], incoming.id)
      : activityPage([incoming, received, hook], hook.id))
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    fireEvent.click((await view.findAllByRole('button', { name: 'Webhook만 보기' }))[0]!)
    fireEvent.change(view.getByRole('combobox', { name: '작업' }), { target: { value: 'receipt:webhook_in' } })
    fireEvent.change(view.getByRole('combobox', { name: '웹훅 표시' }), { target: { value: 'problems' } })
    const restore = await view.findByRole('button', { name: '웹훅 모두로 변경' })
    expect(view.getByRole('button', { name: '수신 필터 해제' })).toBeTruthy()
    expect(view.getByRole('button', { name: 'Webhook 필터 해제' })).toBeTruthy()
    expect(view.queryByText(/이전 수발신 더 보기로/)).toBeNull()
    fireEvent.click(restore)
    await view.findByText('수신됨')
    expect(view.getAllByRole('article')).toHaveLength(1)
    expect(view.queryByText('HTTP 202')).toBeNull()
  })

  it.each([
    ['Webhook만 보기', 'hidden'],
    ['Webhook만 보기', 'problems'],
    ['웹훅 설치 · builds 범위만 보기', 'hidden'],
    ['웹훅 연결 · builds / deployed 범위만 보기', 'problems'],
  ])('resolves a %s conflict with %s without suggesting older receipts', async (selection, mode) => {
    const activity = vi.fn((url: URL) => url.searchParams.has('webhooks')
      ? activityPage([incoming], incoming.id) : activityPage([incoming, hook], hook.id))
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: selection }))
    fireEvent.change(view.getByRole('combobox', { name: '웹훅 표시' }), { target: { value: mode } })
    if (mode === 'problems') {
      fireEvent.change(view.getByRole('combobox', { name: '활동 상태' }), { target: { value: 'succeeded' } })
    }
    await view.findByText('수발신 1건')
    const empty = view.container.querySelector('.ct-empty')?.textContent
    expect(empty).not.toContain('이전 수발신')
    expect(empty).toContain(mode === 'hidden' ? '웹훅 숨김' : '웹훅 문제만')
    fireEvent.click(view.getByRole('button', { name: '웹훅 모두로 변경' }))
    await view.findByText('HTTP 202')
    expect(view.queryByText('#product-reviews')).toBeNull()
    expect(activity.mock.calls.at(-1)![0].search).toBe('')
  })

  it('can still page to a Slack receipt when Webhooks are hidden in a mixed service selection', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    window.localStorage.setItem(key, JSON.stringify({
      compact: false, webhooks: 'hidden', filters: { services: ['webhook', 'slack'] },
    }))
    const activity = (url: URL) => url.searchParams.has('before')
      ? activityPage([{ ...incoming, id: 'd'.repeat(64), ts: 100 }])
      : activityPage([{ ...incoming, service: 'discord' }], incoming.id)
    network({ roster: [{ name: 'unattached', ownership: operator }], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText(/이전 수발신 더 보기로/)
    expect(view.queryByRole('button', { name: '웹훅 모두로 변경' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText('#product-reviews')
  })

  it('distinguishes saved out-of-page scopes and leaves mixed receipt paging available', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const absent = [webhookScope('private-install').key, webhookScope('private-install', 'private-branch').key]
    const tenant = activityScope('tenant', 'T1', 'slack').key
    window.localStorage.setItem(key, JSON.stringify({
      compact: false, webhooks: 'hidden', filters: { scopes: [...absent, tenant] },
    }))
    network({ roster: [{ name: 'unattached', ownership: operator }], activity: () => activityPage([incoming], incoming.id) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText(/이전 수발신 더 보기로/)
    expect(view.queryByRole('button', { name: '웹훅 모두로 변경' })).toBeNull()
    expect(view.container.textContent).not.toContain('private-install')
    expect(view.container.textContent).not.toContain('private-branch')
    expect(view.getByRole('button', { name: '웹훅 설치 · 목록 밖 1 필터 해제' })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '웹훅 연결 · 목록 밖 2 필터 해제' }))
    expect(JSON.parse(window.localStorage.getItem(key)!).filters.scopes).toEqual([absent[0], tenant])
    fireEvent.click(view.getByRole('button', { name: '작업 공간 · 서버 · 목록 밖 2 필터 해제' }))
    await view.findByRole('button', { name: '웹훅 모두로 변경' })
  })

  it('restarts only receipt pagination on visibility changes and discards late pages', async () => {
    let finish!: (value: Response) => void
    const delayed = new Promise<Response>(resolve => { finish = resolve })
    const problem = { ...hook, state: 'unconfirmed', http_status: 502 }
    const activity = vi.fn((url: URL) => {
      const mode = url.searchParams.get('webhooks')
      const before = url.searchParams.get('before')
      if (!mode) return before ? delayed : activityPage([incoming], incoming.id)
      return before ? activityPage([problem]) : activityPage([incoming], incoming.id)
    })
    network({ activity, roster: [{ name: 'unattached', ownership: operator }] })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    fireEvent.click(await view.findByRole('button', { name: '이전 수발신 더 보기' }))
    await waitFor(() => expect(activity).toHaveBeenCalledTimes(2))
    fireEvent.change(view.getByRole('combobox', { name: '웹훅 표시' }), { target: { value: 'problems' } })
    fireEvent.click(await view.findByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText('HTTP 502')
    await act(async () => finish(activityPage([hook])))
    expect(view.queryByText('HTTP 202')).toBeNull()
    expect(activity.mock.calls.slice(2).map(([url]) => Object.fromEntries(url.searchParams))).toEqual([
      { webhooks: 'problems' }, { webhooks: 'problems', before: incoming.id },
    ])
  })

  it('restores today on return from a link after midnight without losing a saved hour of zero', async () => {
    vi.useFakeTimers({ toFake: ['Date'] })
    try {
      vi.setSystemTime(new Date(2026, 2, 31, 23, 55))
      const key = timelinePreferenceKey(authSession.value)!
      window.localStorage.setItem(key, JSON.stringify({
        compact: false, webhooks: 'hidden', filters: { ...recentRange(1), hour: 0 },
      }))
      const activity = (url: URL) => activityPage(url.searchParams.get('webhooks') === 'hidden'
        ? [{ ...incoming, ts: Date.now() / 1000 }] : [hook])
      network({ roster: [{ name: 'unattached', ownership: operator }], activity })
      resetRouterForTests(connectorTimelinePath({ kind: 'webhook', installation: 'builds' }))
      const view = render(html`<${route} />`)
      await view.findByText('HTTP 202')
      vi.setSystemTime(new Date(2026, 3, 1, 0, 5))
      fireEvent.click(view.getByRole('button', { name: '내 보기로' }))
      fireEvent.click(view.getByRole('button', { name: /^기간/ }))
      expect((view.getByLabelText('시작일') as HTMLInputElement).value).toBe(recentRange(1).from)
      expect(view.getByRole('button', { name: /^00:00–00:59/, pressed: true })).toBeTruthy()
      await view.findByText('#product-reviews')
      expect(view.queryByText('HTTP 202')).toBeNull()
    } finally { vi.useRealTimers() }
  })

  it('restores a project selection for a call that writes the GitHub repository in another case', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const scopes = [activityScope('project', 'team/show', 'github').key]
    window.localStorage.setItem(key, JSON.stringify({ compact: true, webhooks: 'hidden', filters: { scopes } }))
    network({ githubInput: { repository_full_name: 'Team/Show' } })
    connectStudio(true)
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByRole('button', { name: 'GitHub · team/show 필터 해제' })
    expect(view.container.querySelectorAll('.ct-row')).toHaveLength(1)
    expect(view.container.querySelector('.ct-operation')?.getAttribute('title')).toBe('github_get_pr_info')
  })

  it('retires only detached project scopes on disk even without a service picker selection', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const project = activityScope('project', 'acme/web', 'github').key
    const keep = [activityScope('tenant', 'T1', 'slack').key, webhookScope('github', 'deploy').key]
    window.localStorage.setItem(key, JSON.stringify({
      compact: false, webhooks: 'all', filters: { scopes: [project, ...keep] },
    }))
    network({ activity: () => activityPage([{ ...incoming, tenant_id: 'T1' }]) })
    connectStudio(true)
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    expect(JSON.parse(window.localStorage.getItem(key)!).filters.scopes).toEqual([project, ...keep])
    connectStudio(false)
    view.rerender(html`<${route} />`)
    await waitFor(() => expect(JSON.parse(window.localStorage.getItem(key)!).filters.scopes).toEqual(keep))
    view.unmount()
    const again = render(html`<${route} />`)
    await again.findByText('#product-reviews')
    expect(again.queryByRole('button', { name: /프로젝트 · 목록 밖/ })).toBeNull()
  })

  it('does not suggest receipt paging for an Atlassian site scope', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    window.localStorage.setItem(key, JSON.stringify({
      compact: false, webhooks: 'all', filters: { scopes: [activityScope('tenant', 'studio', 'atlassian').key] },
    }))
    network({ roster: [{ name: 'unattached', ownership: operator }], activity: () => activityPage([incoming], incoming.id) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('수발신 1건')
    expect(view.container.querySelector('.ct-empty')?.textContent).not.toContain('이전 수발신')
  })

  it('does not restore an already retired tool-only filter on return from a link', async () => {
    network({ activity: () => activityPage([hook]) })
    connectStudio(true)
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    fireEvent.click(view.getByRole('button', { name: 'GitHub만 보기' }))
    expect(view.getByRole('button', { name: 'GitHub 필터 해제' })).toBeTruthy()
    connectStudio(false)
    view.rerender(html`<${route} />`)
    await view.findByRole('article', { name: 'art · Notion · misc' })
    expect(view.queryByRole('button', { name: /github 필터 해제/i })).toBeNull()
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'webhook', installation: 'builds' })))
    await view.findByText('HTTP 202')
    fireEvent.click(view.getByRole('button', { name: '내 보기로' }))
    expect(view.queryByRole('button', { name: /github 필터 해제/i })).toBeNull()
    await view.findByRole('article', { name: 'art · Notion · misc' })
    view.unmount()
    const again = render(html`<${route} />`)
    await again.findByRole('article', { name: 'art · Notion · misc' })
  })

  it('recomputes a saved date shortcut on the next visit while retaining an explicit hour of zero', async () => {
    const key = timelinePreferenceKey(authSession.value)!
    const old = { ...recentRange(7, new Date(2021, 11, 31)), hour: 0 }
    window.localStorage.setItem(key, JSON.stringify({ compact: false, webhooks: 'all', filters: old }))
    const midnight = new Date()
    midnight.setHours(0, 0, 0, 0)
    network({ roster: [], activity: () => activityPage([{ ...hook, ts: midnight.getTime() / 1000 }]) })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    fireEvent.click(view.getByRole('button', { name: /^기간/ }))
    expect((view.getByLabelText('시작일') as HTMLInputElement).value).toBe(recentRange(7).from)
    expect(view.getByRole('button', { name: /^00:00–00:59/, pressed: true })).toBeTruthy()
  })

  it('changes between a messenger and Keeper tool history without restarting either source', async () => {
    const activity = vi.fn(() => activityPage([incoming, hook]))
    const { calls } = network({ activity })
    const messenger = connectorTimelinePath({ kind: 'service', service: 'slack', keeper: 'unattached' })
    resetRouterForTests(messenger)
    const view = render(html`<${route} />`)
    const settings = await view.findByRole('link', { name: 'Slack · unattached 메신저 설정' })
    expect(settings.getAttribute('href')).toBe('#/settings/connectors?connector=slack&keeper=unattached')
    await waitFor(() => expect(calls).toHaveLength(3))
    expect(view.getAllByRole('article')).toHaveLength(1)
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'tools', keeper: 'studio' })))
    await view.findByText('#1 · studio revision')
    expect(view.getAllByRole('article')).toHaveLength(1)
    expect(view.getByRole('link', { name: 'GitHub · studio 도구 설정' }).getAttribute('href'))
      .toBe('#/keepers/studio/config?section=oauth&provider=github')
    expect(activity).toHaveBeenCalledTimes(1)
    expect(calls).toHaveLength(3)
  })

  function connectStudio(connected: boolean) {
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper: new Map([
      ['studio', connected ? [github] : []], ['art', [notion]],
    ]) }))
  }

  it.each([
    { kind: 'tools', keeper: 'studio' },
    { kind: 'service', service: 'github', keeper: 'studio' },
  ] as const)('keeps $kind link filters after detaching the last service until explicit removal', async target => {
    network()
    connectStudio(true)
    resetRouterForTests(connectorTimelinePath(target))
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    connectStudio(false)
    view.rerender(html`<${route} />`)
    await view.findByText('불러온 기록에 일치하는 활동이 없습니다.')
    expect(view.queryByRole('article')).toBeNull()
    const removeKeeper = view.getByRole('button', { name: 'studio 필터 해제' })
    if (target.kind === 'service') {
      fireEvent.click(removeKeeper)
      expect(view.queryByRole('article')).toBeNull()
      fireEvent.click(view.getByRole('button', { name: /github 필터 해제/i }))
    } else {
      fireEvent.click(view.getByRole('button', { name: '필터 초기화' }))
    }
    await view.findByRole('article', { name: 'art · Notion · misc' })
  })

  it('treats a service picked again after resetting its link as an ordinary filter on detach', async () => {
    network()
    connectStudio(true)
    resetRouterForTests(connectorTimelinePath({ kind: 'service', service: 'github' }))
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    fireEvent.click(view.getByRole('button', { name: '필터 초기화' }))
    await view.findByRole('article', { name: 'art · Notion · misc' })
    fireEvent.click(view.getByRole('button', { name: 'GitHub만 보기' }))
    expect(view.getByRole('button', { name: 'GitHub 필터 해제' })).toBeTruthy()
    connectStudio(false)
    view.rerender(html`<${route} />`)
    await view.findByRole('article', { name: 'art · Notion · misc' })
    expect(view.queryByRole('button', { name: /github 필터 해제/i })).toBeNull()
  })

  it('hands all four result slots to a new route once its delayed tool history arrives', async () => {
    const roster = ['art', 'audio', 'design', 'print', 'voice'].map(name => ({ name, ownership: operator }))
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({
      byKeeper: new Map(roster.map(({ name }) => [name, [github]])),
    }))
    let release!: () => void
    const hold = new Promise<void>(resolve => { release = resolve })
    const blocked: AbortSignal[] = []
    const { calls } = network({ roster, beforeRead: async (path, signal, read) => {
      if (read?.keeper === 'voice') await hold
      if (path.endsWith('/tool-result') && !path.endsWith('/voice/tool-result') && signal) {
        blocked.push(signal)
        await new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }))
      }
    } })
    resetRouterForTests(connectorTimelinePath({ kind: 'service', service: 'github' }))
    const view = render(html`<${route} />`)
    await waitFor(() => expect(blocked).toHaveLength(4))
    act(() => resetRouterForTests(connectorTimelinePath({ kind: 'tools', keeper: 'voice' })))
    expect(view.queryByRole('article')).toBeNull()
    expect(blocked.some(signal => signal.aborted)).toBe(false)
    await act(async () => { release() })
    await view.findByText('#1 · voice revision')
    expect(blocked.every(signal => signal.aborted)).toBe(true)
    expect(calls.slice().sort()).toEqual(roster.map(k => k.name))
  })

  it('asks the server for problems before the receipt limit and restores the full binding', async () => {
    const normal = Array.from({ length: 100 }, (_, index) => ({
      ...hook, id: (index + 1).toString(16).padStart(64, '0'), ts: 850 - index,
      kind: 'webhook_in', state: 'received', http_status: null, kept: true,
    }))
    const rejected = { ...hook, kind: 'webhook_rejected', state: 'rejected', http_status: 403 }
    const activity = vi.fn((url: URL) => activityPage(url.searchParams.get('webhooks') === 'problems'
      ? [incoming, rejected] : normal))
    network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const name = '공용 · 웹훅 수신 100건 · builds / deployed'
    const group = await view.findByRole('region', { name })
    expect(within(group).getByText('넘기지 않음')).toBeTruthy()
    expect(within(group).queryByRole('checkbox')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '웹훅 문제만' }))
    await view.findByText('#product-reviews')
    expect(view.getByText('HTTP 403')).toBeTruthy()
    expect(view.queryByRole('region', { name })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '웹훅 모두 보기' }))
    await view.findByRole('region', { name })
    expect(activity.mock.calls.map(([url]) => url.search)).toEqual(['', '?webhooks=problems', ''])
  })

  it('links only webhook receipts to their own installation, independent of Keeper and binding', async () => {
    const activity = vi.fn(() => activityPage([
      incoming,
      { ...hook, id: 'f'.repeat(64), ts: 280, keeper: 'studio', service: 'webhook',
        installation: 'radio-live', kind: 'webhook_in', state: 'received', http_status: null },
      hook,
    ]))
    network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    const link = (id: string) => view.getByRole('link', { name: '웹훅 설정 · ' + id + ' / deployed' })
    await view.findByText('HTTP 202')
    expect(link('radio-live').getAttribute('href')).toBe('#/lanes/addons/radio-live?view=settings')
    expect(link('builds').getAttribute('href')).toBe('#/lanes/addons/builds?view=settings')
    const conversation = view.getByText('#product-reviews').closest('article')
    expect(conversation?.querySelector('a[href*="/lanes/addons"]')).toBeNull()
    expect(conversation?.querySelector('.ct-settings')?.getAttribute('href')).toBe('#/settings/connectors?connector=slack&keeper=unattached')
    expect(conversation?.querySelector('time a')?.getAttribute('href')).toBe('#/keepers?view=connectors&receipt=' + incoming.id)
    fireEvent.click(view.getByRole('button', { name: '수신' }))
    await waitFor(() => expect(view.queryByText('HTTP 202')).toBeNull())
    expect(link('radio-live').getAttribute('href')).toBe('#/lanes/addons/radio-live?view=settings')
    expect(view.queryAllByRole('link', { name: /웹훅 설정/ })).toHaveLength(1)
    expect(activity).toHaveBeenCalledTimes(1)
  })

  it('opens without tool connections and pages external activity without dropping the filter', async () => {
    const activity = vi.fn((url: URL) => url.searchParams.has('before')
      ? activityPage([{ ...hook, id: 'f'.repeat(64), ts: 10, state: 'unconfirmed', http_status: 503 }])
      : activityPage([hook], hook.id))
    const { calls } = network({ roster: [], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    fireEvent.click(view.getByRole('button', { name: '발신' }))
    fireEvent.click(view.getByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText('HTTP 503')
    expect(view.getByText('전송 미확인')).toBeTruthy()
    expect(activity.mock.calls.at(-1)?.[0].searchParams.get('before')).toBe(hook.id)
    expect(view.getByRole('button', { name: '발신' }).getAttribute('aria-pressed')).toBe('true')
    expect(view.queryByRole('button', { name: '이전 수발신 더 보기' })).toBeNull()
    expect(calls).toEqual([])
  })

  it('keeps the channel filter and focused search while the first tool connections arrive', async () => {
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedLoading())
    const activity = vi.fn(() => activityPage([incoming, hook]))
    network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('HTTP 202')
    fireEvent.click(view.getByRole('button', { name: '발신' }))
    const field = view.getByRole('searchbox')
    if (!(field instanceof HTMLInputElement)) throw new Error('Expected a search input')
    field.focus()
    fireEvent.change(field, { target: { value: 'builds' } })
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper: new Map([['studio', [github]]]) }))
    view.rerender(html`<${route} />`)
    await view.findByText('도구 이력 1/1명 조회')
    expect(document.activeElement).toBe(field)
    expect(field.value).toBe('builds')
    expect(view.getByRole('button', { name: '발신' }).getAttribute('aria-pressed')).toBe('true')
    expect(view.getAllByRole('article')).toHaveLength(1)
    expect(activity).toHaveBeenCalledTimes(1)
  })

  it('indicates how to find a matching receipt before the current page', async () => {
    const activity = (url: URL) => url.searchParams.has('before')
      ? activityPage([hook]) : activityPage([incoming], incoming.id)
    network({ roster: [keepers[3]!], activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    fireEvent.click(view.getByRole('button', { name: '발신' }))
    await view.findByText(/불러온 기록에 일치하는 활동이 없습니다/)
    fireEvent.click(view.getByRole('button', { name: '이전 수발신 더 보기' }))
    await view.findByText('HTTP 202')
    expect(view.queryByText(/불러온 기록에 일치하는 활동이 없습니다/)).toBeNull()
  })

  it('keeps tool results when malformed delivery evidence is refused and permits an independent retry', async () => {
    const activity = vi.fn().mockImplementationOnce(() => activityPage([{ ...hook, http_status: 502 }]))
      .mockImplementation(() => activityPage([incoming]))
    const { calls } = network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    expect(view.queryByText('HTTP 502')).toBeNull()
    const count = calls.length
    fireEvent.click(await view.findByRole('button', { name: '수발신 다시 시도' }))
    await view.findByText('#product-reviews')
    expect(calls).toHaveLength(count)
    act(() => { authSession.value = makeSignedInSession({ role: 'worker' }); bumpSessionEpoch() })
    await waitFor(() => expect(view.queryByText('#product-reviews')).toBeNull())
  })

  it('retains the first page while retrying a repeated cursor, independently of tool connections', async () => {
    const activity = vi.fn<(url: URL) => Response>()
      .mockImplementationOnce(() => activityPage([incoming], incoming.id))
      .mockImplementationOnce(() => activityPage([incoming], incoming.id))
      .mockImplementation(() => activityPage([hook]))
    const { calls } = network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#product-reviews')
    await view.findByText('#1 · studio revision')
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper: new Map() }))
    view.rerender(html`<${route} />`)
    expect(view.queryByText('#1 · studio revision')).toBeNull()
    expect(view.getByText('#product-reviews')).toBeTruthy()
    const before = calls.length
    fireEvent.click(view.getByRole('button', { name: '이전 수발신 더 보기' }))
    const retry = await view.findByRole('button', { name: '수발신 다시 시도' })
    expect(view.getAllByText('#product-reviews')).toHaveLength(1)
    fireEvent.click(retry)
    await view.findByText('HTTP 202')
    expect(activity.mock.calls.map(([url]) => url.searchParams.get('before'))).toEqual([null, incoming.id, incoming.id])
    expect(calls).toHaveLength(before)
  })

  it('discards an old page that finishes after an account change', async () => {
    let finish!: (value: Response) => void
    const delayed = new Promise<Response>(resolve => { finish = resolve })
    const activity = vi.fn().mockImplementationOnce(() => delayed).mockImplementation(() => activityPage([hook]))
    network({ activity })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    expect(activity).toHaveBeenCalledTimes(1)
    act(() => {
      authSession.value = makeSignedInSession({ role: 'admin', accountId: 'next' })
      bumpSessionEpoch()
    })
    await view.findByText('HTTP 202')
    await act(async () => { finish(activityPage([incoming])); await delayed })
    expect(view.queryByText('#product-reviews')).toBeNull()
    expect(view.getByText('HTTP 202')).toBeTruthy()
  })

  it('opens on demand on the feed, and the records join only visible connected Keepers and filter without another history read', async () => {
    const { calls, originals } = network()
    resetRouterForTests(connectorTimelinePath())
    const view = renderInShell(html`<${route} />`)
    const tab = await view.findByRole('link', { name: '기록' }, { timeout: 4500 })
    expect(calls).toEqual([])
    act(() => resetRouterForTests(tab.getAttribute('href')!.slice(1)))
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
    resetRouterForTests(records)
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

  it('reconciles active subscriptions by operator through a failed refresh and an unrelated roster change', async () => {
    const roster = keepers.slice(0, 2)
    const studio = changes.socket('one'), art = changes.socket('one')
    const opened: string[] = []
    network({ roster, extra: (url, init) => {
      if (url.pathname !== '/api/v1/connector-changes') return
      if (init?.method !== 'POST') {
        if (new Headers(init?.headers).get(OBSERVER_INSTANCE_HEADER) !== 'one') return new Response(null, { status: 409 })
        return Response.json({ ...changes.picker, instance: 'one', keeper: url.searchParams.get('keeper') })
      }
      const { keeper } = JSON.parse(String(init.body))
      opened.push(keeper)
      return keeper === 'studio' ? studio.response : art.response
    } })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    fireEvent.click(view.getByRole('button', { name: '변경 구독' }))
    for (const [keeper, stream] of [['studio', studio], ['art', art]] as const) {
      fireEvent.change(view.getByRole('combobox', { name: '서비스 · Keeper' }), {
        target: { value: JSON.stringify([keeper, 'github']) },
      })
      fireEvent.click(await view.findByRole('button', { name: '구독 시작' }))
      await act(async () => stream.send(changes.ack({ ...changes.ready(), keeper, slots: [] }) + changes.update(1)))
    }
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    const rows = () => view.container.querySelectorAll('article[data-flow="change"]')
    await waitFor(() => expect(rows()).toHaveLength(2))
    const byKeeper = new Map([['studio', [github]], ['art', [github]]])
    vi.mocked(readKeeperIdentityConnections).mockReturnValue({
      kind: 'value', stale: true, data: { byKeeper }, updatedAt: Date.now(),
      refreshError: { kind: 'server', status: 503, code: null, message: 'retry', retryable: true },
    })
    view.rerender(html`<${route} />`)
    expect(rows()).toHaveLength(2)
    expect(view.queryByText('#1 · studio revision')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '변경 구독' }))
    expect(view.getAllByRole('button', { name: /구독 중지/ })).toHaveLength(2)
    expect(view.queryByRole('combobox', { name: '서비스 · Keeper' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '닫기' }))

    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedLoading())
    roster.push({ name: 'added', ownership: operator })
    await act(async () => { await loadKeeperRosterSource('listing', 'manual') })
    await act(async () => studio.send(changes.update(2)))
    await waitFor(() => expect(rows()).toHaveLength(3))
    expect(studio.cancel).not.toHaveBeenCalled()
    expect(art.cancel).not.toHaveBeenCalled()
    roster[1] = { name: 'art', ownership: { kind: 'person', owner_account_id: 'other' } }
    await act(async () => { await loadKeeperRosterSource('listing', 'manual') })
    await waitFor(() => expect(art.cancel).toHaveBeenCalledOnce())
    expect(rows()).toHaveLength(2)
    expect(studio.cancel).not.toHaveBeenCalled()
    vi.mocked(readKeeperIdentityConnections).mockReturnValue(observedValue({ byKeeper: new Map() }))
    view.rerender(html`<${route} />`)
    expect(studio.cancel).toHaveBeenCalledOnce()
    expect(rows()).toHaveLength(0)
    expect(opened).toEqual(['studio', 'art'])
  })

  it('retains a Keeper filter and the deeper history across a connection switch, but evicts detached results', async () => {
    const { limits, originals } = network({ full: true })
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    const pane = view.getByRole('region', { name: '작업 공간 커넥터' })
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
    resetRouterForTests(records)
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
    resetRouterForTests(records)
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
    resetRouterForTests(records)
    const view = render(html`<${route} />`)
    await view.findByText('#1 · studio revision')
    const before = calls.length
    act(() => {
      authSession.value = makeSignedInSession({ role: 'worker', accountId: 'next' })
      bumpSessionEpoch()
    })
    await waitFor(() => expect(view.queryByText('#1 · studio revision')).toBeNull())
    expect(calls).toHaveLength(before)
  })

  describe('folded by the clock', () => {
    const at = (hour: number, minute: number, second = 0) => new Date(2026, 11, 19, hour, minute, second).getTime() / 1000
    const lines = (view: ReturnType<typeof render>) => Array.from(view.container.querySelectorAll<HTMLElement>('.ct-window'))
    const totals = (view: ReturnType<typeof render>) => Object.fromEntries(lines(view).map(line =>
      [line.querySelector('.ct-window-range')!.textContent, line.querySelector('.ct-window-state')!.lastElementChild!.textContent]))
    const fold = (filters: object = {}, minutes = 15) => window.localStorage.setItem(timelinePreferenceKey(authSession.value)!,
      JSON.stringify({ compact: false, webhooks: 'all', window: minutes, filters }))
    let made = 0
    const arrival = (ts: number) => ({ id: (++made).toString(16).padStart(64, '0'), ts, keeper: null, service: 'webhook', kind: 'webhook_in',
      state: 'received', label: 'review', installation: 'builds', http_status: null })
    type Wire = Omit<ReturnType<typeof arrival>, 'keeper' | 'installation'> & { keeper: string | null; installation: string | null }

    /** The receipts of a server: a page, a page of a period, and the counts of one. */
    function receiptServer(rows: readonly Wire[]) {
      const asked: URL[] = []
      const answer = (url: URL) => {
        const counting = url.pathname === '/api/v1/external-activity/counts'
        if (!counting && url.pathname !== '/api/v1/external-activity') return
        asked.push(url)
        const { searchParams: p } = url
        const [from, until] = [Number(p.get('from') ?? 0), Number(p.get('until') ?? Infinity)]
        const before = p.get('before')
        const rest = rows.slice(before ? rows.findIndex(row => row.id === before) + 1 : 0).filter(row =>
          row.ts >= from && row.ts < until && (p.get('webhooks') !== 'hidden' || row.service !== 'webhook'))
        if (!counting) return activityPage(rest.slice(0, 100), rest.length > 100 ? rest[99]!.id : null)
        const counts = new Map<string, { count: number }>()
        for (const { ts, keeper, service, kind, state } of rest) {
          const group = { at: Math.floor(ts / 300) * 300, keeper, service, kind, state }
          const key = JSON.stringify(group)
          counts.set(key, { ...group, count: (counts.get(key)?.count ?? 0) + 1 })
        }
        return Response.json({ schema: 'masc.external_activity.counts.v1', step: 300, from, counts: [...counts.values()] })
      }
      return { asked, answer }
    }
    const studio = keepers.filter(keeper => keeper.name === 'studio')
    const noCalls = (url: URL, init?: RequestInit) => {
      const read = toolCallsRead(url, init)
      return read ? toolCallsReply(read) : undefined
    }

    it('counts the receipts it has not read, and reads an opened stretch without changing the count', async () => {
      const server = receiptServer([
        ...Array.from({ length: 103 }, (_, i) => arrival(at(21, 10) - i)),
        { ...incoming, keeper: 'studio', ts: at(20, 50) },
        ...Array.from({ length: 150 }, (_, i) => arrival(at(20, 20) - i)),
      ])
      fold()
      network({ roster: studio, extra: (url, init) => server.answer(url) ?? noCalls(url, init) })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      const whole = { '21:00–21:15': '103건', '20:45–21:00': '1건', '20:15–20:30': '150건' }
      await waitFor(() => expect(totals(view)).toEqual(whole))

      fireEvent.click(lines(view)[2]!)
      await view.findByRole('region', { name: /웹훅 수신 100건/ })
      expect(totals(view)).toEqual(whole)
      fireEvent.click(await view.findByRole('button', { name: '더 읽기' }))
      await view.findByRole('region', { name: /웹훅 수신 150건/ })
      expect(totals(view)).toEqual(whole)
      expect(view.queryByRole('button', { name: '더 읽기' })).toBeNull()

      // A refresh drops what was read. The open stretch reads its records again.
      fireEvent.click(view.getByRole('button', { name: '새로고침' }))
      await waitFor(() => expect(view.queryByRole('region', { name: /웹훅 수신 150건/ })).toBeNull())
      await view.findByRole('region', { name: /웹훅 수신 100건/ })
      await waitFor(() => expect(totals(view)).toEqual(whole))
    })

    it.each([{ services: ['slack'], messagesOnly: true }, { keepers: ['studio'] }])('reads past the webhooks of a stretch when the list shows none: %o', async filters => {
      const server = receiptServer([
        ...Array.from({ length: 101 }, (_, i) => arrival(at(21, 10) - i)),
        ...Array.from({ length: 300 }, (_, i) => arrival(at(20, 29) - i)),
        ...Array.from({ length: 120 }, (_, i) => ({ ...incoming, id: (++made).toString(16).padStart(64, '0'), keeper: 'studio', ts: at(20, 20) - i })),
      ])
      fold(filters)
      network({ roster: studio, extra: (url, init) => server.answer(url) ?? noCalls(url, init) })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(totals(view)).toEqual({ '20:15–20:30': '120건' }))
      fireEvent.click(lines(view)[0]!)
      fireEvent.click(await view.findByRole('button', { name: '더 읽기' }))
      await waitFor(() => expect(view.queryByRole('button', { name: '더 읽기' })).toBeNull())
      expect(totals(view)).toEqual({ '20:15–20:30': '120건' })
      const stretch = server.asked.filter(url => url.searchParams.has('from') && !url.pathname.endsWith('/counts'))
      expect(stretch.map(url => url.searchParams.get('webhooks'))).toEqual(['hidden', 'hidden'])
    })

    it.each([500, 403])('marks a stretch whose receipts could not be counted (%s)', async status => {
      const server = receiptServer([...Array.from({ length: 101 }, (_, i) => arrival(at(21, 10) - i)),
        { ...incoming, keeper: 'studio', ts: at(20, 50) }])
      fold()
      let broken = true
      const refused = vi.fn(() => Response.json({}, { status }))
      network({ roster: studio, extra: (url, init) => broken && url.pathname.endsWith('/counts') ? refused() : server.answer(url) ?? noCalls(url, init) })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(refused).toHaveBeenCalled())
      await waitFor(() => expect(totals(view)).toEqual({ '21:00–21:15': '100건 이상' }))
      const asked = refused.mock.calls.length
      await new Promise(resolve => setTimeout(resolve, 50))
      expect(refused).toHaveBeenCalledTimes(asked)

      broken = false
      fireEvent.click(view.getByRole('button', { name: '다시 세기' }))
      await waitFor(() => expect(totals(view)).toEqual({ '21:00–21:15': '101건', '20:45–21:00': '1건' }))
      expect(view.queryByRole('button', { name: '다시 세기' })).toBeNull()
    })

    it('reads the connected calls behind a busy Keeper’s newest page, as far back as the list shows', async () => {
      const call = (ts: number) => ({ tool: 'github_get_pr_info', ts, executionId: 'pr-' + ts, turnRef: 'trace#studio#' + Math.floor(ts) })
      const earlier = [at(20, 50), at(20, 35)]
      const reads: ToolCallsRead[] = []
      const server = receiptServer([{ ...incoming, keeper: 'studio', ts: at(20, 10) }])
      let broken = true
      fold()
      network({ roster: studio, extra: (url, init) => {
        const read = toolCallsRead(url, init)
        if (!read) return server.answer(url)
        if (read.kind === 'recent') return toolCallsReply(read, {
          calls: [call(at(21, 10)), ...Array.from({ length: 49 }, (_, i) => ({ tool: 'read', ts: at(21, 9) - i }))] })
        reads.push(read)
        return broken ? Response.json({}, { status: 503 })
          : toolCallsReply(read, { calls: earlier.filter(ts => ts >= read.from && ts < read.until).map(call), ledgerFrom: at(20, 30) })
      } })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(reads).not.toHaveLength(0))
      await waitFor(() => expect(totals(view)).toEqual({ '21:00–21:15': '1건 이상', '20:00–20:15': '1건 이상' }))
      const troubled = () => Array.from(view.container.querySelectorAll('details bdi'), name => name.textContent)
      await waitFor(() => expect(troubled()).toEqual(['studio']))
      broken = false
      fireEvent.click(view.getByRole('button', { name: '새로고침' }))
      // The log itself begins at 20:30, and nothing says there were no calls before it.
      await waitFor(() => expect(totals(view)).toEqual({ '21:00–21:15': '1건', '20:45–21:00': '1건', '20:30–20:45': '1건', '20:00–20:15': '1건 이상' }))
      // It asks from the oldest row of any tool, not from the oldest connected call.
      expect(reads.at(-1)).toMatchObject({ kind: 'calls', keeper: 'studio' })
      expect(reads.at(-1)!.until).toBeCloseTo(at(21, 9) - 48, 1)
      expect(reads.at(-1)!.from).toBe(at(21, 15) - 40 * 15 * 60)
      expect(troubled()).toEqual(['studio'])
    })

    it.each([['ok', '1건'], ['coverage_gap', '1건 이상']])('marks a line only when the log lost calls in what it shows (%s)', async (health, total) => {
      fold()
      const call = { tool: 'github_get_pr_info', ts: at(21, 10), executionId: 'pr', turnRef: 'trace#studio#1' }
      const periods = vi.fn()
      network({ roster: studio, extra: (url, init) => {
        const read = toolCallsRead(url, init)
        if (!read) return
        if (read.kind === 'calls') periods()
        // The newest page speaks of any call the whole log lost.
        return toolCallsReply(read, { health: read.kind === 'recent' ? 'coverage_gap' : health, calls: [call] })
      } })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(periods).toHaveBeenCalled())
      await new Promise(resolve => setTimeout(resolve, 50))
      await waitFor(() => expect(totals(view)).toEqual({ '21:00–21:15': total }))
      // The notice names a Keeper under the same condition.
      expect(Array.from(view.container.querySelectorAll('details bdi'), name => name.textContent)).toEqual(health === 'ok' ? [] : ['studio'])
    })

    it('does not take a time for one without calls while nobody has said where the log begins', async () => {
      const server = receiptServer([{ ...incoming, keeper: 'studio', ts: at(20, 50) }, { ...incoming, id: 'e'.repeat(64), keeper: 'studio', ts: at(20, 10) }])
      const call = { tool: 'github_get_pr_info', ts: at(20, 40), executionId: 'pr', turnRef: 'trace#studio#1' }
      let broken = true
      fold()
      network({ roster: studio, extra: (url, init) => {
        const read = toolCallsRead(url, init)
        if (!read) return server.answer(url)
        return broken && read.kind === 'calls' ? Response.json({}, { status: 503 }) : toolCallsReply(read, { calls: [call] })
      } })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      // The log holds a call of 20:40, so it is known to reach back to there.
      await waitFor(() => expect(view.container.querySelectorAll('details bdi')).toHaveLength(1))
      expect(totals(view)).toEqual({ '20:45–21:00': '1건', '20:30–20:45': '1건 이상', '20:00–20:15': '1건 이상' })
      broken = false
      fireEvent.click(view.getByRole('button', { name: '새로고침' }))
      await waitFor(() => expect(totals(view)).toEqual({ '20:45–21:00': '1건', '20:30–20:45': '1건', '20:00–20:15': '1건' }))
      expect(view.queryByRole('button', { name: /이전 더 보기$/ })).toBeNull()
    })

    it('does not take the time before the log begins for a time without calls', async () => {
      const server = receiptServer([{ ...incoming, keeper: 'studio', ts: at(20, 50) }, { ...incoming, id: 'e'.repeat(64), keeper: 'studio', ts: at(20, 10) }])
      fold()
      network({ roster: studio, extra: (url, init) => {
        const read = toolCallsRead(url, init)
        return read ? toolCallsReply(read, { ledgerFrom: at(20, 30) }) : server.answer(url)
      } })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(totals(view)).toEqual({ '20:45–21:00': '1건', '20:00–20:15': '1건 이상' }))
    })

    const hour = 3600
    const busy = (reads: ToolCallsRead[], earlier: readonly number[]) => (url: URL, init?: RequestInit) => {
      const read = toolCallsRead(url, init)
      if (!read) return
      // The newest page is full, and none of it is a call of a connected service.
      if (read.kind === 'recent') return toolCallsReply(read, { calls: Array.from({ length: 50 }, (_, i) => ({ tool: 'read', ts: at(21, 9) - i })) })
      reads.push(read)
      return toolCallsReply(read, { calls: earlier.filter(ts => ts >= read.from && ts < read.until)
        .map(ts => ({ tool: 'github_get_pr_info', ts, executionId: 'pr-' + ts, turnRef: 'trace#studio#' + Math.floor(ts) })) })
    }

    it('reads on from the newest pages when nothing in them is for the list', async () => {
      const reads: ToolCallsRead[] = []
      fold()
      network({ roster: studio, extra: busy(reads, [at(20, 50)]) })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(totals(view)).toEqual({ '20:45–21:00': '1건' }))
    })

    it('reads the chosen past day alone, and nothing between it and now', async () => {
      const midnight = at(0, 0)
      const noon = midnight - 12 * hour
      const server = receiptServer([
        ...Array.from({ length: 300 }, (_, i) => arrival(at(21, 10) - i)),
        ...Array.from({ length: 120 }, (_, i) => arrival(noon + 4 * hour + 600 - i)),
      ])
      const reads: ToolCallsRead[] = []
      const calls = busy(reads, [at(20, 50), at(9, 0), noon + 4 * hour + 60])
      fold({ from: '2026-12-18', to: '2026-12-18' })
      network({ roster: studio, extra: (url, init) => server.answer(url) ?? calls(url, init) })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(totals(view)).toEqual({ '16:00–16:15': '121건' }))
      for (const read of reads) expect(read.until).toBeLessThan(midnight + 1)
      const counts = server.asked.filter(url => url.pathname.endsWith('/counts'))
      expect(counts.map(url => [url.searchParams.get('until'), url.searchParams.get('before')])).toEqual([[String(midnight), null]])
    })

    it('says a day that was read whole is empty', async () => {
      const reads: ToolCallsRead[] = []
      fold({ from: '2026-12-18', to: '2026-12-18' }, 60)
      network({ roster: studio, extra: busy(reads, [at(20, 50)]) })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(view.container.querySelector('.ct-count')!.textContent).toMatch(/0건/))
      expect(reads.at(-1)!.from).toBe(at(0, 0) - 24 * hour)
    })

    it('reads further back from a list that begins with the oldest', async () => {
      const reads: ToolCallsRead[] = []
      fold({ oldest: true })
      network({ roster: studio, extra: busy(reads, [at(20, 50), at(8, 5)]) })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(totals(view)).toEqual({ '20:45–21:00': '1건' }))
      fireEvent.click(await view.findByRole('button', { name: /이전 더 보기$/ }))
      await waitFor(() => expect(Object.keys(totals(view))).toEqual(['08:00–08:15', '20:45–21:00']))
    })

    it('does not read a month of records to reach one old match', async () => {
      const old = at(20, 50) - 30 * 24 * hour
      const server = receiptServer([
        ...Array.from({ length: 50 }, (_, i) => arrival(at(21, 10) - i)),
        { ...incoming, keeper: 'studio', ts: old },
        ...Array.from({ length: 200 }, (_, i) => arrival(old - 600 - i)),
      ])
      const reads: ToolCallsRead[] = []
      const calls = busy(reads, [])
      fold({ keepers: ['studio'] })
      network({ roster: studio, extra: (url, init) => server.answer(url) ?? calls(url, init) })
      resetRouterForTests(records)
      const view = render(html`<${route} />`)
      await waitFor(() => expect(reads).not.toHaveLength(0))
      await waitFor(() => expect(totals(view)).toEqual({ '20:45–21:00': '1건 이상' }))
      expect(reads.map(read => read.from)).toEqual([at(21, 15) - 10 * hour])
      expect(server.asked.filter(url => url.pathname.endsWith('/counts'))).toHaveLength(0)
    })
  })
})
