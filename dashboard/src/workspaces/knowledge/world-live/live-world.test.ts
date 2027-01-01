// @vitest-environment jsdom
import { act, cleanup, fireEvent, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../../core/auth'
import { keeperRosterSources, observerConnected, observerLastEventId, resetObserverStateForTests, startObserverStream } from '../../../core/observer'
import { resetRelayEnvironmentForTest } from '../../../core/relay-environment'
import { resourceCache } from '../../../core/resource-cache'
import { resetTimeWindowForTests } from '../../../core/time-window'
import { html } from '../../../lib/html'
import { MEMORY_ANALYSIS_PATH, MEMORY_CONFLICTS_PATH, MEMORY_HISTORY_PATH, MEMORY_RELATIONS_PATH, ROUTE, WORLD_LIVE_PATH } from '../../../routes/paths'
import { navigate, resetRouterForTests } from '../../../routes/router'
import * as clipboard from '../../../components/common/copyable-code'
import { worldMemoryEventHref, worldMemoryReplyHref } from '../../../routes/world-memory-link'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { fakeBoard, fakeComment, fakePost } from '../../../test-support/board-graphql'
import { gqlCandleLedgerReady, gqlCandleLedgerUnavailable } from '../../../test-support/candle-graphql'
import { graphqlOperation, graphqlVariables } from '../../../test-support/graphql-request'
import { makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope } from '../../../test-support/keepers-graphql'
import { renderInShell } from '../../../test-support/relay-shell'
import { RoutedScreen } from '../../../test-support/routed-screen'
import { addedEdge, claimChange, fakeWorldLog } from '../../../test-support/world-log-graphql'
import { worldMemoryGraphqlBody, type WorldMemorySaid } from '../../../test-support/world-memory-graphql'
import { executionKey, planningKey } from '../../work/task-sources'
import { MemoryTab } from '../memory-tab'

function task(taskId: string, title: string, goalId: string | null) {
  return {
    id: btoa(`Task:${taskId}`), taskId, title, goalId,
    description: 'hidden-description', contract: null, priority: 2,
    createdAt: '2026-12-02T08:00:00Z', lastTransitionAt: '2026-12-02T08:30:00Z',
    lifecycle: { __typename: 'TaskInProgress', assigneeName: 'han' },
    unansweredRejection: null, flawRejections: [], handoff: null,
  }
}

const change = (seq: number, claim: string) => claimChange({
  seq, claim, claimId: 'wf-1', revision: seq, at: `2026-12-02T09:0${seq}:00Z`,
})
const reply = (text: string, sources: number[] = [1], selected = sources, selectors: string[] = []) => Response.json({
  text, sources, selected, runtime_id: 'host-model', selector_runtime_ids: selectors, reviewer_runtime_id: 'reader',
})

interface RequestBody {
  mode: string
  theme: string
  question: string | null
  focus: number | null
  incomplete: string[]
  memory_matches?: number
  outside_view?: { kind: string; read_gap: boolean }[]
  memory_range?: { from_unix: number; to_unix: number; missing_evidence: number }
  evidence: { kind: string; title?: string; ref?: string; text?: string; state?: string; next?: number
    seq?: number; fact_id?: string; revision?: number }[]
}

function openWorld({ revision = 2, ledger = true, crew = ['han'], initial = undefined as WorldMemorySaid | undefined,
  olderTasks = 0, unreadableTask = false } = {}) {
  const log = fakeWorldLog([change(1, '부두 공사'), change(2, '부두 개방')])
  const board = fakeBoard([
    fakePost('private', { visibility: 'DIRECT', title: '비공개 편지' }),
    fakePost('unlisted', { visibility: 'UNLISTED', title: '목록 밖 편지' }),
    fakePost('open', { title: '배 시간', comments: [
      fakeComment('old', { content: '기존 시간' }), fakeComment('now', { author: 'park', content: '오후에 출항' }),
    ] }),
  ])
  const host = {
    revision,
    world: initial ?? { claims: [{ claimId: 'wf-1', claim: '부두 개방' }] } as WorldMemorySaid,
    operations: [] as unknown[],
    holdWorld: null as Promise<void> | null,
    holdCurator: null as Promise<void> | null,
    holdHistory: null as Promise<void> | null,
    historyOffline: false,
    maps: [] as unknown[],
    ledger,
    balance: '9007199254740993000',
    answer: async () => reply('사관의 답변'),
    requests: [] as RequestBody[],
    compare: async () => new Response(null, { status: 404 }),
    comparisons: [] as unknown[],
    review: async () => new Response(null, { status: 503 }),
    writes: [] as unknown[],
  }
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    if (new URL(url, 'http://world.test').pathname === '/api/v1/dashboard/world-observer') {
      host.requests.push(JSON.parse(String(init?.body)))
      return host.answer()
    }
    if (log.asks(input, init)) {
      const response = log.answer(input, init)
      if (host.holdHistory) await host.holdHistory
      return host.historyOffline ? Response.json({ message: 'offline' }, { status: 503 }) : response
    }
    const operation = graphqlOperation(input, init)
    host.operations.push(operation)
    switch (operation) {
      case 'WorldReviewSaveMutation':
        host.writes.push(graphqlVariables(input, init))
        return host.review()
      case 'WorldProposalQuery':
        host.comparisons.push(graphqlVariables(input, init))
        return host.compare()
      case 'MemoryTabWorldMemoryQuery':
        host.maps.push(graphqlVariables(input, init))
        if (host.holdWorld) await host.holdWorld
        return Response.json(worldMemoryGraphqlBody({
          ...host.world,
          log: { __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: host.revision },
        }))
      case 'CuratorConflictsQuery':
        if (host.holdCurator) await host.holdCurator
        return Response.json({ data: { workspaceMemoryLedger: {
          status: 'AVAILABLE', conflicts: [{ id: 'group-id', text: '따로 읽은 분류', members: [
            { sourceState: 'PRESENT', currentClaim: '분류 원문' },
          ] }],
        } } })
      case 'WorldBoardQuery': return board.fetch(input, init)
      case 'KeeperRosterRelayQuery': return Response.json(makeKeepersRosterGqlEnvelope({
        observer_instance_id: 'room', keepers: crew.map(name => ({ name, phase: 'running', health: 'healthy', keepalive_running: true })),
      }))
      case 'KeeperTurnsRelayQuery': return Response.json(makeKeepersTurnsGqlEnvelope({
        observer_instance_id: 'room', keepers: crew.map((name, i) => ({
          keeper_name: name, status: 'ok', chat_control_token: 'private-control',
          turn: {
            started_at_unix: 120, turn_ref: 'private-ref', owner_key: 'private-owner', interrupt_token: 'private-interrupt',
            preview: {
              activity: 'streaming', status_text: 'private-status', text_tail: 'private-text', updated_at_unix: 130 - i,
              work_context: { task_id: 'task-2', start_reasons: ['private-reason'] },
            },
          },
        })),
      }))
      case 'TaskSourcesExecutionQuery': return Response.json({ data: { tasks: {
        __typename: 'TasksSnapshot',
        currentTasks: [task('task-1', '관련 없는 배', null), task('task-2', '선체 수리', 'goal-1'),
          ...(unreadableTask ? [task('task-broken', '', null)] : [])],
        backlog: { todo: 0, claimed: 0, inProgress: unreadableTask ? 3 : 2, awaitingVerification: 0, done: olderTasks, cancelled: 0 },
      } } })
      case 'TaskSourcesPlanningQuery': return Response.json({ data: { planning: {
        __typename: 'PlanningSnapshot',
        goals: [
          { id: 'g2', goalId: 'goal-2', title: '도면 작성', phase: { kind: 'COMPLETED', resumePhase: null } },
          { id: 'g1', goalId: 'goal-1', title: '운항 재개', phase: { kind: 'EXECUTING', resumePhase: null } },
        ],
      } } })
      case 'PulseCandleLedgerQuery': return Response.json({ data: host.ledger
        ? gqlCandleLedgerReady({ supply: {
          issuedMilli: host.balance, burnedMilli: '0', circulatingMilli: host.balance, activeKeepers: 1,
        } }) : gqlCandleLedgerUnavailable('failed') })
      default: return new Response(null, { status: 404 })
    }
  }))
  const view = renderInShell(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  const click = (name: RegExp | string) => fireEvent.click(view.getByRole('button', { name }))
  return { host, log, board, view, click }
}

beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  resetTimeWindowForTests()
  resetRouterForTests(WORLD_LIVE_PATH)
  resourceCache.clearAll()
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetObserverStateForTests()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

it('uses the received scalar limit, keeps the full overlong draft, then sends the corrected question', async () => {
  const { host, view, click, log } = openWorld()
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  log.observerLimits = { questionChars: 3, excerptChars: 17 }
  click('다시 읽기')
  const preview = (await view.findByText(/해설 서버에 보낼 기록/)).closest('details')!
  preview.open = true
  fireEvent(preview, new Event('toggle'))
  await view.findByText(/최대 17자까지 발췌/)
  const question = view.getByRole('textbox')
  fireEvent.change(question, { target: { value: '🌊부두?' } })
  expect(question).toHaveProperty('value', '🌊부두?')
  expect(question.getAttribute('aria-invalid')).toBe('true')
  expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', true)
  fireEvent.submit(question.closest('form')!)
  expect(host.requests).toEqual([])
  fireEvent.change(question, { target: { value: ' 🌊부두 ' } })
  expect(question.getAttribute('aria-invalid')).toBeNull()
  host.answer = async () => reply('입항 기록', [1], [1], ['selector'])
  click('물어보기')
  await view.findByText('입항 기록')
  expect(host.requests.map(row => row.question)).toEqual(['🌊부두'])
  log.observerLimits = { questionChars: 0, excerptChars: -1 }
  click('다시 읽기')
  await waitFor(() => expect(log.operations).toHaveLength(3))
  await waitFor(() => expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', false))
  expect(view.queryByText(/질문을 0자|최대 -1자/)).toBeNull()
  expect(host.requests).toHaveLength(1)
})

it('lets a whole-world question reach a later Keeper and Goal, then sends every participant of a pinned Task', async () => {
  const crew = ['a', 'b', 'c', 'dawn', 'tide']
  const { host, view, click } = openWorld({ crew })
  await view.findByRole('button', { name: /· Goal · 2건/ })
  await view.findByRole('button', { name: /· Task · 2건/ })
  const cast = within(await view.findByRole('group', { name: '활동 중인 Keeper' }))
  await cast.findByRole('button', { name: /tide/ })
  const question = '완료한 일 말고, tide가 맡은 항로는 어때?'
  fireEvent.change(view.getByRole('textbox'), { target: { value: question } })
  host.answer = async () => {
    const rows = host.requests[0]!.evidence
    const turn = rows.findIndex(row => row.title === 'tide') + 1
    const task = rows.findIndex(row => row.ref === 'task-2') + 1
    const goal = rows.findIndex(row => row.ref === 'goal-1') + 1
    return reply('선택한 항로', [goal, turn], [turn, task, goal], ['selector'])
  }
  click('물어보기')
  await view.findByText('선택한 항로')
  const request = host.requests[0]!
  expect(request).toMatchObject({ focus: null, question })
  const rows = request.evidence
  const tide = rows.find(row => row.title === 'tide')!
  const task = rows[tide.next! - 1]!
  expect(task).toMatchObject({ kind: 'task', ref: 'task-2', state: 'in_progress' })
  expect(rows[task.next! - 1]).toMatchObject({ kind: 'goal', ref: 'goal-1', state: 'executing' })
  expect(rows.find(row => row.ref === 'goal-2')?.state).toBe('completed')
  expect(JSON.stringify(request)).not.toMatch(/private-|hidden-description|비공개 편지|목록 밖 편지/)
  expect(view.getByRole('link', { name: /Goal · 운항 재개/ }).getAttribute('href')).toBe('#/work/goals/goal-1')
  click(/· Task · 2건/)
  click(/선체 수리/)
  host.answer = async () => reply('함께하는 사람들', [1], host.requests[1]!.evidence.map((_, i) => i + 1))
  click('지금 해설')
  await view.findByText('함께하는 사람들')
  const participants = host.requests[1]!.evidence.filter(row => row.kind === 'turn')
  expect(participants.map(row => row.title).sort()).toEqual(crew)
  expect(participants.every(row => row.next === 1)).toBe(true)
})

it('opens a single recorded event outside the period without substituting a present claim or a different event', async () => {
  resetRouterForTests(MEMORY_HISTORY_PATH)
  const { view, host, log, click } = openWorld()
  await view.findByRole('heading', { name: '부두 개방' })
  const search = view.getByRole('searchbox')
  fireEvent.change(search, { target: { value: '공사' } })
  click(/부두 공사.*r1/)
  const paper = () => within(view.getByRole('region', { name: '기억 본문' }))
  const event = paper().getByRole('link', { name: /이 변경만 열기/ })
  expect(event.getAttribute('href')).toBe('#/knowledge/memory?section=history&change=1')
  const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
  try {
    click('기록 링크 복사')
    const link = new URL(copy.mock.calls[0]![0])
    expect(link.hash).toBe(event.getAttribute('href'))
    expect(link.search).toBe('')
    expect(decodeURI(link.href)).not.toContain('공사')
  } finally { copy.mockRestore() }
  const at = '2026-10-24T08:00:00Z'
  log.changes = [
    claimChange({ at: '2026-12-02T09:01:00Z', seq: 1, revision: 1, claimId: 'wf-1', claim: '부두 공사',
      currentRef: { claimId: 'wf-1', revision: 4, category: 'fact' } }),
    ...log.changes.filter(row => row.seq !== 1),
    claimChange({ at, seq: 48, revision: 4, claimId: 'night-shift', kind: 'RETRACTED', claim: '야간 출항 금지' }),
    addedEdge({ at, seq: 49, fromFactId: 'night-enabled', replacement: {
      predecessorFactId: 'night-shift', predecessorClaim: '야간 출항 금지', successorClaim: '신호등을 켜면 출항 가능',
    } }),
  ]
  log.observedRev = 49
  const visit = (seq: number) => act(() => { navigate(worldMemoryEventHref(seq).slice(1)) })
  visit(48)
  await view.findByRole('heading', { name: '야간 출항 금지' })
  expect(paper().queryByRole('link', { name: /기록된 판 분석/ })).toBeNull()
  expect(view.queryByRole('radio', { name: '24시간' })).toBeNull()
  expect(view.queryByRole('searchbox')).toBeNull()
  expect(document.activeElement).toBe(view.getByRole('region', { name: '기억 본문' }))
  log.recordedAt = change => change.seq === 49 ? null : change.recordedAt
  visit(49)
  await view.findByRole('heading', { name: '신호등을 켜면 출항 가능' })
  expect(paper().getByText(/기록 시각 미상/)).toBeTruthy()
  expect(view.queryByText(/기록을 확인할 수 없습니다/)).toBeNull()
  expect(paper().getByText('야간 출항 금지')).toBeTruthy()
  visit(48)
  await view.findByRole('heading', { name: '야간 출항 금지' })
  expect(view.queryByText('신호등을 켜면 출항 가능')).toBeNull()
  log.changes = log.changes.filter(row => row.seq !== 48)
  click('다시 읽기')
  await view.findByText(/r48 기록을 확인할 수 없습니다/)
  expect(view.queryByText('야간 출항 금지')).toBeNull()
  expect(view.queryByRole('button', { name: '기록 링크 복사' })).toBeNull()
  visit(1)
  await view.findByRole('heading', { name: '부두 공사' })
  expect(paper().getByText(/당시 1판 · 현재 4판/)).toBeTruthy()
  expect(paper().getByRole('link', { name: /기록된 판 분석/ }).getAttribute('href'))
    .toBe(worldMemoryReplyHref({ factId: 'wf-1', revision: 1, updatedSeq: 1 }))
  expect(log.askedChanges()).toEqual([48, 49, 48, 48, 1])
  expect(log.askedPeriods()).toEqual(['WINDOW_24H'])
  expect(host.maps).toEqual([])
  expect(log.faults).toEqual([])
  act(() => { navigate(MEMORY_HISTORY_PATH) })
  await view.findByRole('heading', { name: '부두 공사' })
  expect(view.getByRole('searchbox')).toHaveProperty('value', '공사')
  expect(document.activeElement).toBe(view.getByRole('button', { name: /부두 공사.*r1/ }))
  expect(host.requests).toEqual([])
})

it.each(['wrong number', 'extra undated change'])('rejects a numbered read with a %s before filtering dates', async problem => {
  resetRouterForTests(worldMemoryEventHref(2).slice(1))
  const { view, log, host, click } = openWorld()
  await view.findByRole('heading', { name: '부두 개방' })
  log.returned = () => problem === 'wrong number' ? log.changes.slice(0, 1) : log.changes
  if (problem === 'extra undated change') log.recordedAt = row => row.seq === 1 ? null : row.recordedAt
  click('다시 읽기')
  const paper = within(view.getByRole('region', { name: '기억 본문' }))
  await paper.findByText(/기억을 읽지 못했습니다/)
  expect(paper.queryByRole('heading')).toBeNull()
  expect(paper.queryByRole('button', { name: '기록 링크 복사' })).toBeNull()
  expect(log.askedChanges()).toEqual([2, 2])
  expect(log.faults).toEqual([])
  expect(host.maps).toEqual([])
  expect(host.requests).toEqual([])
})

it('rejects a malformed event link before dispatching a log or map request', async () => {
  resetRouterForTests(MEMORY_HISTORY_PATH + '&change=0')
  const { view, host, log } = openWorld()
  for (const value of ['0', '48xyz', '2147483648', '-1']) {
    act(() => { navigate(MEMORY_HISTORY_PATH + '&change=' + value) })
    expect(view.getByRole('alert').textContent).toMatch(/주소/)
  }
  expect(host.maps).toEqual([])
  expect(log.operations).toEqual([])
  expect(host.requests).toEqual([])
})

it('opens current memory alone, keeps the chosen sentence across sections and separates recorded and classified conflicts', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const west = { claimId: 'west', revision: 4, updatedSeq: 4, claim: '썰물에도 서쪽 부두를 쓴다.', supportingKeepers: ['mist'] }
  const east = { claimId: 'east', revision: 2, updatedSeq: 2, claim: '썰물에는 부두를 비운다.', supportingKeepers: ['moon'] }
  const { view, host, log, click } = openWorld({ revision: 8, initial: {
    claims: [east, west, { claimId: 'third', claim: '점검은 정오에 한다.', updatedSeq: 7 }],
    edges: [{ fromFactId: 'west', toFactId: 'east', createdSeq: 8, kind: 'CONTRADICTS', reason: '사용 시간대가 겹칩니다.' }],
  } })
  await view.findByRole('heading', { name: '점검은 정오에 한다.' })
  expect(host.maps).toEqual([{ includeWriters: false }])
  expect(log.operations).toEqual([])
  expect(host.operations).toEqual(['MemoryTabWorldMemoryQuery'])
  expect(view.queryByRole('textbox')).toBeNull()
  expect(view.queryByRole('radio', { name: '24시간' })).toBeNull()
  expect(view.getByRole('link', { name: '관계 지도' }).getAttribute('href')).toBe('#' + MEMORY_RELATIONS_PATH)
  const search = view.getByRole('searchbox', { name: '현재 기억 검색' })
  fireEvent.change(search, { target: { value: 'mist' } })
  const list = () => within(view.getByRole('list', { name: '기록 목록' }))
  fireEvent.click(list().getByRole('button', { name: /서쪽 부두/ }))
  expect(view.getByRole('heading', { name: west.claim })).toBeTruthy()
  expect(view.getByText('사용 시간대가 겹칩니다.')).toBeTruthy()
  expect(host.comparisons).toHaveLength(0)
  expect(host.requests).toHaveLength(0)
  act(() => { navigate(MEMORY_CONFLICTS_PATH) })
  expect(list().getAllByRole('button')).toHaveLength(2)
  expect(list().queryByRole('button', { name: /정오/ })).toBeNull()
  expect(host.operations).toEqual(['MemoryTabWorldMemoryQuery'])
  click('분류 읽기')
  await view.findByText('분류 원문')
  expect(host.operations).toEqual(['MemoryTabWorldMemoryQuery', 'CuratorConflictsQuery'])
  expect(list().getAllByRole('button')).toHaveLength(2)
  act(() => { navigate(MEMORY_HISTORY_PATH) })
  await view.findByRole('heading', { name: '부두 개방' })
  expect(view.queryByText('분류 원문')).toBeNull()
  expect(view.getByRole('radio', { name: '24시간', checked: true })).toBeTruthy()
  expect(log.operations).toEqual(['WorldReaderQuery'])
  expect(host.requests).toEqual([])
  act(() => { navigate(ROUTE.knowledgeMemory) })
  await view.findByRole('heading', { name: west.claim })
  expect(view.getByRole('searchbox')).toHaveProperty('value', 'mist')
  expect(list().getAllByRole('button')).toHaveLength(1)
  click('AI에 질문')
  const question = view.getByRole('textbox')
  fireEvent.change(question, { target: { value: '어느 시간대에 주의할까요?' } })
  expect(host.requests).toEqual([])
  host.answer = async () => reply('근거를 대조한 설명', [1, 2], [1, 2])
  click('물어보기')
  await view.findByText('근거를 대조한 설명')
  expect(host.requests[0]?.evidence).toEqual([
    { kind: 'memory', fact_id: 'west', revision: 4 }, { kind: 'memory', fact_id: 'east', revision: 2 },
  ])
  expect(JSON.stringify(host.requests)).not.toMatch(/mist|분류 원문|점검은 정오/)
  expect(view.queryByRole('button', { name: /근거 .* 지도에서 보기/ })).toBeNull()
  expect(view.queryByText(/해설 당시 출처/)).toBeNull()
  const one = { n: 1, revision: 4, curator_sources: 'one_claim' }
  const two = { n: 2, revision: 2, curator_sources: 'in_conflict' }
  const ask = (memory_classifications: unknown) => {
    host.answer = async () => Response.json({
      text: '제안된 규정을 읽었습니다.', selected: [1, 2], sources: [1], reviewed_memory: [2],
      selector_runtime_ids: [], runtime_id: 'narrator', reviewer_runtime_id: 'reader', memory_classifications,
    })
    click('물어보기')
  }
  ask([two, one])
  await view.findByText('제안된 규정을 읽었습니다.')
  const cited = within(view.getByRole('list', { name: '해설의 근거' }))
  expect(cited.getByRole('link').textContent).toContain(west.claim)
  expect(cited.getByText(/하나의 주장으로 분류/)).toBeTruthy()
  fireEvent.click(view.getByText('AI 해설 및 근거 검토'))
  const checked = within(view.getByRole('list', { name: '인용 외에 검토한 기억' }))
  expect(checked.getByRole('link').textContent).toContain(east.claim)
  expect(checked.getByText(/출처 간 이견/)).toBeTruthy()
  for (const bad of [[one], [two, two], [one, { ...two, revision: 3 }], [one, { ...two, curator_sources: 'unknown' }]]) {
    ask(bad)
    await view.findByText(/출처 분류와 기억을 대조할 수 없습니다/)
    expect(view.queryByText('제안된 규정을 읽었습니다.')).toBeNull()
    expect(view.queryByRole('list', { name: '해설의 근거' })).toBeNull()
  }
  expect(host.comparisons).toHaveLength(0)
})

type PersonalMark = NonNullable<WorldMemorySaid['myReviews']>[number]
const mark = (seq: number, decision: PersonalMark['decision'] = 'UNREVIEWED', generation = 0): PersonalMark => ({
  seq, version: seq.toString(16).padStart(64, '0'), decision, generation,
  changeId: generation ? generation.toString(16).padStart(64, 'a') : null,
})
const receipt = (review: PersonalMark) => Response.json({ data: { saveWorldMemoryReview: { outcome: 'SAVED', review } } })

it('keeps the paper and draft in place, steps on demand and shares a confirmed mark with the exact change', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const { view, host, log, click } = openWorld({ initial: {
    claims: [
      { claimId: 'wf-1', revision: 2, updatedSeq: 2, claim: '부두 개방' },
      { claimId: 'wf-2', revision: 1, updatedSeq: 1, claim: '부두 점검' },
    ],
    myReviews: [mark(1), mark(2)],
  } })
  const title = await view.findByRole('heading', { name: '부두 개방' })
  const choice = () => view.getByRole('combobox', { name: '내 표시로 거르기' })
  const filter = (value: string) => fireEvent.change(choice(), { target: { value } })
  const list = () => within(view.getByRole('list', { name: '기록 목록' }))
  click('AI에 질문')
  const draft = view.getByRole('textbox')
  fireEvent.change(draft, { target: { value: '선박은요?' } })
  fireEvent.change(view.getByRole('searchbox'), { target: { value: '부두' } })
  filter('UNREVIEWED')
  expect(host.writes).toEqual([])
  let finish!: (response: Response) => void
  host.review = () => new Promise(resolve => { finish = resolve })
  const button = view.getByRole('button', { name: '나중에 보기' })
  button.focus()
  fireEvent.click(button)
  await view.findByText('내 표시 저장 중…')
  click('이 판 확인')
  expect(button.getAttribute('aria-pressed')).toBe('false')
  expect(list().getAllByRole('button')).toHaveLength(2)
  await waitFor(() => expect(host.writes).toEqual([{
    seq: 2, version: mark(2).version, decision: 'LATER', expectedChangeId: null, scope: 'CURRENT',
  }]))
  const later = mark(2, 'LATER', 1)
  await act(async () => finish(receipt(later)))
  await view.findByRole('button', { name: '나중에 보기', pressed: true })
  expect(view.getByRole('heading', { name: '부두 개방' })).toBe(title)
  expect(document.activeElement).toBe(button)
  expect(list().getAllByRole('button')).toHaveLength(1)
  expect(draft).toHaveProperty('value', '선박은요?')
  click('다음 결과')
  expect(view.getByRole('heading', { name: '부두 점검' })).toBeTruthy()
  filter('LATER')
  fireEvent.click(list().getByRole('button', { name: /부두 개방.*나중에 보기/ }))
  expect(host.maps).toHaveLength(1)
  expect(host.requests).toEqual([])
  expect(host.comparisons).toEqual([])
  // A slower history read still carries the first, unchecked generation.
  log.myReviews = [mark(2)]
  act(() => { navigate(worldMemoryEventHref(2).slice(1)) })
  await view.findByRole('button', { name: '나중에 보기', pressed: true })
  const checked = mark(2, 'CHECKED', 2)
  host.review = async () => receipt(checked)
  click('이 변경 확인')
  await view.findByRole('button', { name: '이 변경 확인', pressed: true })
  expect(host.writes[1]).toEqual({
    seq: 2, version: later.version, decision: 'CHECKED', expectedChangeId: later.changeId, scope: 'HISTORY',
  })
  act(() => { navigate(ROUTE.knowledgeMemory) })
  await view.findByRole('button', { name: '이 판 확인', pressed: true })
  expect(choice()).toHaveProperty('value', 'LATER')
  expect(view.queryByRole('list', { name: '기록 목록' })).toBeNull()
  click('내 표시 전체 보기')
  expect(list().getByRole('button', { name: /부두 개방.*확인함/ })).toBeTruthy()
  host.review = async () => receipt(mark(2, 'UNREVIEWED', 3))
  click('이 판 확인')
  await view.findByRole('button', { name: '이 판 확인', pressed: false })
  expect(host.writes[2]).toEqual({
    seq: 2, version: later.version, decision: 'UNREVIEWED', expectedChangeId: checked.changeId, scope: 'CURRENT',
  })
  expect(host.writes).toHaveLength(3)
  expect(view.getByRole('textbox')).toHaveProperty('value', '선박은요?')
  click('물어보기')
  await waitFor(() => expect(host.requests).toHaveLength(1))
  expect(JSON.stringify(host.requests)).not.toContain(later.version)
  expect(JSON.stringify(host.requests)).not.toContain(checked.changeId)
  expect(host.requests[0]?.question).toBe('선박은요?')
  expect(log.faults).toEqual([])
})

it.each([
  ['CONFLICT', /다른 창/], ['STALE', /판이나 권한/], ['UNAVAILABLE', /저장할 수/],
  ['UNCERTAIN', /저장 여부/], ['wrong version', /저장 여부/], ['lost reply', /저장 여부/],
] as const)('reconciles %s with a fresh authorized read and never repeats the mutation', async (outcome, notice) => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const { view, host, click } = openWorld({ initial: {
    claims: [{ claimId: 'wf-1', claim: '부두 개방' }], myReviews: [mark(1)],
  } })
  host.review = async () => outcome === 'wrong version' ? receipt({ ...mark(1, 'LATER', 1), version: mark(2).version })
    : outcome === 'lost reply' ? new Response(null, { status: 503 })
      : Response.json({ data: { saveWorldMemoryReview: { outcome, review: null } } })
  fireEvent.click(await view.findByRole('button', { name: '나중에 보기' }))
  await view.findByText(notice)
  expect(view.getByRole('button', { name: '나중에 보기' }).getAttribute('aria-pressed')).toBe('false')
  click('이 판 확인')
  click('나중에 보기')
  expect(host.writes).toHaveLength(1)
  expect(host.maps).toHaveLength(1)
  host.world = { ...host.world, myReviews: [mark(1, 'CHECKED', 1)] }
  click('다시 읽기')
  await view.findByRole('button', { name: '이 판 확인', pressed: true })
  expect(host.writes).toHaveLength(1)
  expect(host.maps).toHaveLength(2)
  expect(view.queryByText(notice)).toBeNull()
  expect(host.requests).toEqual([])
})

it('does not carry marks across a revision, an unreadable list, ambiguous rows or a session change during save', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  authSession.value = makeSignedInSession({ role: 'worker' })
  const { view, host, click } = openWorld({ initial: {
    claims: [{ claimId: 'wf-1', claim: '부두 공사' }], myReviews: [mark(1, 'CHECKED', 1)],
  } })
  await view.findByRole('button', { name: '이 판 확인', pressed: true })
  expect(view.queryByRole('button', { name: 'AI에 질문' })).toBeNull()
  host.world = { claims: [{ claimId: 'wf-1', claim: '부두 개방', revision: 2, updatedSeq: 2 }], myReviews: null }
  click('다시 읽기')
  await view.findByText(/내 표시를 읽지 못했습니다/)
  expect(view.getByRole('heading', { name: '부두 개방' })).toBeTruthy()
  const later = view.getByRole('button', { name: '나중에 보기' })
  expect(later.getAttribute('aria-disabled')).toBe('true')
  expect(later.hasAttribute('aria-pressed')).toBe(false)
  fireEvent.click(later)
  expect(host.writes).toEqual([])
  host.world = { ...host.world, myReviews: [mark(2), mark(2, 'CHECKED', 1)] }
  click('다시 읽기')
  await view.findByText(/판을 대조할 수 없어/)
  const check = view.getByRole('button', { name: '이 판 확인' })
  expect(check.getAttribute('aria-disabled')).toBe('true')
  expect(check.hasAttribute('aria-pressed')).toBe(false)
  fireEvent.click(check)
  expect(host.writes).toEqual([])
  host.world = { ...host.world, myReviews: [mark(2)] }
  click('다시 읽기')
  await view.findByRole('button', { name: '이 판 확인', pressed: false })
  let finish!: (response: Response) => void
  host.review = () => new Promise(resolve => { finish = resolve })
  click('나중에 보기')
  await waitFor(() => expect(host.writes).toHaveLength(1))
  act(() => {
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ accountId: 'other' })
  })
  await view.findByRole('button', { name: '나중에 보기', pressed: false })
  await act(async () => finish(receipt(mark(2, 'LATER', 1))))
  expect(view.getByRole('button', { name: '나중에 보기', pressed: false })).toBeTruthy()
  act(() => {
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ accountId: 'guest', contentAccess: 'shared_read_only' })
  })
  await view.findByRole('heading', { name: '부두 개방' })
  expect(view.queryByRole('group', { name: '내 표시' })).toBeNull()
  expect(view.queryByRole('combobox', { name: '내 표시로 거르기' })).toBeNull()
  fireEvent.change(view.getByRole('searchbox'), { target: { value: '승선 일정' } })
  expect(view.getByRole('button', { name: '검색어 지우기' })).toBeTruthy()
  expect(view.queryByRole('button', { name: /전체에 질문 쓰기/ })).toBeNull()
  expect(host.requests).toEqual([])
  expect(host.writes).toHaveLength(1)
})

it('follows the exact writing of a current claim and restores its own filtered list without losing a draft', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const { view, host, log, click } = openWorld({ initial: { claims: [
    { claimId: 'wf-1', revision: 2, updatedSeq: 2, claim: '부두 개방', supportingKeepers: ['tide'] },
    { claimId: 'wf-2', revision: 3, updatedSeq: 0, claim: '부두 개방', supportingKeepers: ['mist'] },
  ] } })
  const index = () => within(view.getByRole('list', { name: '기록 목록' }))
  await view.findByRole('heading', { name: '부두 개방' })
  fireEvent.click(index().getByRole('button', { name: /mist/ }))
  const write = () => view.queryByRole('link', { name: /이 판의 변경 보기/ })
  expect(write()).toBeNull()
  expect(view.queryByRole('button', { name: '이 판 링크 복사' })).toBeNull()
  fireEvent.change(view.getByRole('searchbox'), { target: { value: 'tide' } })
  fireEvent.click(index().getByRole('button', { name: /tide/ }))
  expect(log.operations).toEqual([])
  const words = '부두를 열어도 될까요?'
  click('AI에 질문')
  fireEvent.change(view.getByRole('textbox'), { target: { value: words } })
  const address = write()!.getAttribute('href')!
  expect(address).toBe(worldMemoryEventHref(2))
  const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
  try {
    click('이 판 링크 복사')
    expect(new URL(copy.mock.calls[0]![0]).hash).toBe(address)
  } finally { copy.mockRestore() }
  act(() => { navigate(address.slice(1)) })
  await view.findByRole('heading', { name: '부두 개방' })
  expect(log.askedChanges()).toEqual([2])
  expect(log.askedPeriods()).toEqual([])
  expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', true)
  const back = view.getByRole('link', { name: '← 현재 기억으로' }).getAttribute('href')!
  expect(back).toBe('#' + ROUTE.knowledgeMemory)
  act(() => { navigate(back.slice(1)) })
  await view.findByRole('heading', { name: '부두 개방' })
  expect(document.activeElement).toBe(index().getByRole('button', { name: /tide/, pressed: true }))
  expect(view.getByRole('searchbox')).toHaveProperty('value', 'tide')
  expect(view.getByRole('textbox')).toHaveProperty('value', words)
  expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', false)
  // Safari leaves the focus on the element around the page after a click.
  act(() => { navigate(address.slice(1)) })
  await view.findByRole('link', { name: '← 현재 기억으로' })
  view.container.tabIndex = -1
  view.container.focus()
  expect(document.activeElement).toBe(view.container)
  act(() => { navigate(back.slice(1)) })
  await view.findByRole('heading', { name: '부두 개방' })
  expect(document.activeElement).toBe(index().getByRole('button', { name: /tide/, pressed: true }))
  expect(host.requests).toEqual([])
})

it('opens a whole-memory draft from a phrase miss without sending the filter or accepting a stale read', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const west = { claimId: 'west', revision: 2, updatedSeq: 3, claim: '해가 지면 서쪽 부두를 비운다.' }
  const east = { claimId: 'east', revision: 1, updatedSeq: 1, claim: '저녁에는 동쪽에서 승선한다.' }
  const { host, view, click } = openWorld({ revision: 3, initial: { claims: [west, east] } })
  await view.findByRole('heading', { name: west.claim })
  const privateFilter = '야간 항로 (개인 메모)'
  fireEvent.change(view.getByRole('searchbox'), { target: { value: privateFilter } })
  expect(view.queryByRole('textbox')).toBeNull()
  click(/현재 기억 전체에 질문 쓰기/)
  const question = view.getByRole('textbox', { name: /현재 공유 기억 전체/ })
  expect(document.activeElement).toBe(question)
  expect(question).toHaveProperty('value', '')
  const words = '밤에는 어디서 배를 타나요?'
  fireEvent.change(question, { target: { value: words } })
  click('질문 접기')
  click(/현재 기억 전체에 질문 쓰기/)
  expect(view.getByRole('textbox')).toHaveProperty('value', words)
  host.world = { claims: [east] }
  click('다시 읽기')
  const change = await view.findByRole('button', { name: /질문 대상 변경 · 현재 공유 기억 전체/ })
  fireEvent.submit(view.getByRole('textbox').closest('form')!)
  expect(host.requests).toEqual([])
  fireEvent.click(change)
  host.answer = async () => reply('밤에는 동쪽에서 승선합니다.', [1], [1], ['selector'])
  click('물어보기')
  await view.findByText('밤에는 동쪽에서 승선합니다.')
  expect(host.requests).toHaveLength(1)
  const sent = host.requests[0]!
  expect(sent.question).toBe(words)
  expect(sent.focus).toBeNull()
  expect(sent.evidence).toEqual([{ kind: 'memory', fact_id: 'east', revision: 1 }])
  expect(sent.memory_matches).toBeUndefined()
  expect(sent.memory_range).toBeUndefined()
  expect(JSON.stringify(sent)).not.toContain(privateFilter)
  expect(host.writes).toEqual([])
})

it('keeps the history period when an empty local filter leads to a question', async () => {
  resetRouterForTests(MEMORY_HISTORY_PATH)
  const { host, view, log, click } = openWorld()
  await view.findByRole('heading', { name: '부두 개방' })
  fireEvent.change(view.getByRole('searchbox'), { target: { value: '운항 재개' } })
  click(/이 기간의 변경 전체에 질문 쓰기/)
  fireEvent.change(view.getByRole('textbox', { name: /변경 전체/ }), { target: { value: '무엇이 달라졌나요?' } })
  expect(host.requests).toEqual([])
  host.answer = async () => reply('공사 후 부두가 열렸습니다.', [1, 2], [1, 2], ['selector'])
  click('물어보기')
  await view.findByText('공사 후 부두가 열렸습니다.')
  expect(host.requests[0]?.evidence).toEqual([{ kind: 'memory', seq: 2 }, { kind: 'memory', seq: 1 }])
  expect(host.requests[0]?.memory_range?.to_unix).toBe(Date.parse(log.now) / 1000)
  expect(host.requests[0]?.memory_matches).toBeUndefined()
})

it('keeps the range draft on the desk and opens a replacement at the same time as confirming it', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const original = { claimId: 'west', revision: 3, updatedSeq: 4, claim: '서쪽 부두' }
  const other = { claimId: 'east', revision: 1, updatedSeq: 1, claim: '동쪽 부두' }
  const { host, view, click } = openWorld({ revision: 4, initial: { claims: [original, other] } })
  await view.findByRole('heading', { name: original.claim })
  click('AI에 질문')
  click('기억 전체 선택')
  const words = '두 부두가 지금도 열려 있어요?'
  fireEvent.change(view.getByRole('textbox'), { target: { value: words } })
  click(/서쪽 부두.*3판/)
  expect(view.getByRole('textbox')).toHaveProperty('value', words)
  expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', true)
  click(/질문 대상 변경 · 서쪽 부두/)
  host.world = { claims: [other] }
  click('다시 읽기')
  await view.findByText(/선택한 기록은 지금/)
  expect(view.queryByText(/서쪽 부두/)).toBeNull()
  click(/질문 대상 변경 · 동쪽 부두/)
  expect(view.getByRole('heading', { name: other.claim })).toBeTruthy()
  expect(view.queryByRole('button', { name: '원래 기록으로' })).toBeNull()
  expect(host.requests).toHaveLength(0)
  click('물어보기')
  await view.findByText('사관의 답변')
  expect(host.requests).toHaveLength(1)
  expect(host.requests[0]).toMatchObject({ question: words, evidence: [{ kind: 'memory', fact_id: 'east', revision: 1 }] })
})

it('never presents a missing ledger as zero changes and can open the independent current list', async () => {
  resetRouterForTests(MEMORY_HISTORY_PATH)
  const { view, host, log, click } = openWorld()
  await view.findByRole('heading', { name: '부두 개방' })
  expect(host.maps).toEqual([])
  log.storeState = 'MISSING'
  click('다시 읽기')
  const paper = within(view.getByRole('region', { name: '기억 본문' }))
  await paper.findByText(/기억을 읽지 못했습니다/)
  expect(view.queryByText('전체 0건')).toBeNull()
  expect(view.queryByText('부두 개방')).toBeNull()
  expect(paper.getByRole('link', { name: /현재 기억 보기/ }).getAttribute('href')).toBe('#' + ROUTE.knowledgeMemory)
  act(() => { navigate(ROUTE.knowledgeMemory) })
  await view.findByRole('heading', { name: '부두 개방' })
  expect(log.operations).toEqual(['WorldReaderQuery', 'WorldReaderQuery'])
  expect(host.maps).toEqual([{ includeWriters: false }])
  expect(host.requests).toEqual([])
})

it('opens from Memory and follows actual turn, Task and Goal ids without sending the transcript or calling on entry', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const { view, host, click } = openWorld()
  expect((await view.findByRole('link', { name: '세계 보기' })).getAttribute('href')).toBe(`#${WORLD_LIVE_PATH}`)
  act(() => { navigate(WORLD_LIVE_PATH) })
  const cast = within(await view.findByRole('group', { name: '활동 중인 Keeper' }))
  fireEvent.change(view.getByRole('combobox', { name: '세계 테마' }), { target: { value: 'samguk' } })
  fireEvent.click(await cast.findByRole('button', { name: /han/ }))
  await view.findByRole('button', { name: /Goal · 운항 재개/ })
  expect(view.getByRole('textbox', { description: /han/ })).toBeTruthy()
  expect(view.queryByRole('button', { name: /관련 없는 배/ })).toBeNull()
  expect(host.requests).toHaveLength(0)
  host.answer = async () => reply('사관의 답변', [1, 3], [1, 2, 3])
  fireEvent.change(view.getByRole('textbox'), { target: { value: '무엇을 도와?' } })
  click('물어보기')
  await view.findByText('사관의 답변')
  expect(host.requests).toMatchObject([{
    mode: 'observe', question: '무엇을 도와?', focus: 1, theme: expect.stringContaining('사관'),
    evidence: [{ kind: 'turn' }, { kind: 'task' }, { kind: 'goal' }],
  }])
  expect(JSON.stringify(host.requests)).not.toMatch(/private-|hidden-description|관련 없는 배/)
  expect(host.requests[0]?.theme).toContain('board=저잣거리')
  click('근거 2 지도에서 보기')
  const goal = view.getByRole('button', { name: /· Goal · 2건/ })
  expect(goal.getAttribute('aria-description')).toContain('운항 재개')
  fireEvent.click(goal)
  expect(view.getByRole('link', { name: /Goal에서 열기/ }).getAttribute('href')).toBe('#/work/goals/goal-1')
  expect(view.queryByText('사관의 답변')).toBeNull()
  const selected = within(view.getByRole('article'))
  fireEvent.click(selected.getByRole('button', { name: /선체 수리/ }))
  const taskSource = view.getByRole('link', { name: /Task에서 열기/ })
  expect(taskSource.getAttribute('href')).toBe('#/work/tasks/task-2')
  fireEvent.click(within(view.getByRole('article')).getByRole('button', { name: /han/ }))
  expect(view.getByRole('link', { name: /Keeper에서 열기/ }).getAttribute('href')).toContain('/han')
  expect(host.requests).toHaveLength(1)
})

it('keeps a dated answer mounted during work refresh and hides it on loss of access', async () => {
  const { view, host, click } = openWorld()
  const cast = within(await view.findByRole('group', { name: '활동 중인 Keeper' }))
  const person = await cast.findByRole('button', { name: /han/ })
  fireEvent.click(person)
  await view.findByRole('button', { name: /Goal · 운항 재개/ })
  host.answer = async () => reply('당시 관측', [1, 3], [1, 2, 3])
  click('지금 해설')
  const report = await view.findByText('당시 관측')
  click('근거 2 지도에서 보기')
  const mapButton = view.getByRole('button', { name: '근거 2 지도에서 보기' })
  mapButton.focus()
  act(() => {
    for (const key of [keeperRosterSources.turns, executionKey, planningKey]) resourceCache.invalidateKey(key)
  })
  await waitFor(() => expect(mapButton.getAttribute('aria-disabled')).toBe('true'))
  expect(document.activeElement).toBe(mapButton)
  expect(cast.getByRole('button', { name: /han/ })).toBe(person)
  fireEvent.click(person)
  expect(view.queryByRole('link', { name: /Keeper에서 열기/ })).toBeNull()
  expect(view.getByText('당시 관측')).toBe(report)
  click('근거 1 지도에서 보기')
  expect(view.getByText('당시 관측')).toBe(report)
  expect((view.getByRole('button', { name: '지금 해설' }) as HTMLButtonElement).disabled).toBe(true)
  click('다시 읽기')
  await waitFor(() => expect(mapButton.getAttribute('aria-disabled')).toBe('false'))
  expect(cast.getByRole('button', { name: /han/ })).toBe(person)
  expect(view.getByRole('link', { name: /Keeper에서 열기/ }).getAttribute('href')).toContain('/han')
  expect(view.getByText('당시 관측')).toBe(report)
  expect(view.getByRole('button', { name: /· Goal · 2건/ }).getAttribute('aria-description')).toContain('운항 재개')
  act(() => resourceCache.rejectFrame(executionKey, currentSessionEpoch(), {
    kind: 'forbidden', status: 403, code: null, message: 'denied', retryable: false,
  }))
  // The Task was selected but not cited. The narrator still read it.
  await waitFor(() => expect(view.queryByText('당시 관측')).toBeNull())
  expect(host.requests).toHaveLength(1)
})

function liveUpdates() {
  let events!: ReadableStreamDefaultController<Uint8Array>
  const stream = new ReadableStream<Uint8Array>({ start(controller) { events = controller } })
  const running = startObserverStream({
    fetchImpl: async () => new Response(stream, { headers: observerHeaders }), autoReconnect: false,
  })
  const notify = (id: number, change: object) => {
    const data = JSON.stringify({ type: 'workspace_dataset_changed', ...change })
    events.enqueue(new TextEncoder().encode(`id: ${id}\ndata: ${data}\n\n`))
  }
  return { notify, close: () => act(async () => { events.close(); await running }) }
}

it('explains an interrupted classification read, drops the late result and keeps view choices after rechecking', async () => {
  const { notify, close } = liveUpdates()
  let finish!: () => void
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const { view, host, click } = openWorld()
    fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
    const notice = /분류를 다시 읽어 주세요/
    notify(1, { dataset: 'memory_sources' })
    await waitFor(() => expect(observerLastEventId.value).toBe('1'))
    expect(view.queryByText(notice)).toBeNull()
    host.holdCurator = new Promise<void>(resolve => { finish = resolve })
    click('분류 읽기')
    await view.findByText('분류를 읽고 있습니다.')
    notify(2, { dataset: 'memory_sources' })
    await view.findByText(notice)
    await act(async () => finish())
    expect(view.queryByText('분류 원문')).toBeNull()
    expect(view.getByText(notice)).toBeTruthy()
    click('분류 읽기')
    const filter = await view.findByRole('combobox', { name: '확인 가능한 원문' })
    fireEvent.change(filter, { target: { value: 'incomplete' } })
    const summary = view.getByText('확인된 원문 1건 보기')
    fireEvent.click(summary)
    fireEvent(summary.closest('details')!, new Event('toggle'))
    notify(3, { dataset: 'memory_sources' })
    await view.findByText(notice)
    expect(view.queryByText('분류 원문')).toBeNull()
    click('분류 읽기')
    expect((await view.findByText('분류 원문')).closest('details')?.open).toBe(true)
    expect(view.getByRole('combobox', { name: '확인 가능한 원문' })).toHaveProperty('value', 'incomplete')
    expect(view.queryByText(notice)).toBeNull()
    expect(host.requests).toEqual([])
  } finally {
    finish?.()
    await close()
  }
})

it('withdraws only the changed Keeper sources, including late reads, while the same shared record stays in use', async () => {
  const { notify, close } = liveUpdates()
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const { view, host, click, log } = openWorld()
    await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
    fireEvent.change(view.getByRole('combobox', { name: '기억 범위' }), { target: { value: 'current' } })
    click('기억 찾기')
    const statement = await view.findByRole('heading', { name: '부두 개방' })
    const original = (currentClaim: string) => Response.json({ data: { workspaceMemoryLedger: {
      status: 'AVAILABLE', worldProposal: { factId: 'wf-1', revision: 1, commonClaim: null, proposers: [
        { keeperId: 'ivy', complete: true, members: [
          { disposition: { kind: 'CLAIM' }, sourceState: 'PRESENT', currentClaim },
        ] },
      ] },
    } } })
    host.compare = async () => original('열어 둔 원문')
    click('제안 출처 대조')
    await view.findByText('열어 둔 원문')
    click('분류 읽기')
    await view.findByText('분류 원문')
    const search = view.getByRole('searchbox')
    fireEvent.change(search, { target: { value: '개방' } })
    search.focus()
    notify(1, { dataset: 'memory_sources' })
    await waitFor(() => expect(view.queryByText('열어 둔 원문')).toBeNull())
    expect(view.queryByText('분류 원문')).toBeNull()
    expect(view.getByText(/분류를 다시 읽어 주세요/).getAttribute('role')).toBe('status')
    expect(view.getByRole('heading', { name: '부두 개방' })).toBe(statement)
    expect(document.activeElement).toBe(search)
    expect(search).toHaveProperty('value', '개방')
    expect(host.comparisons).toHaveLength(1)
    let finish!: (value: Response) => void
    host.compare = () => new Promise(resolve => { finish = resolve })
    click('출처 다시 읽기')
    await waitFor(() => expect(host.comparisons).toHaveLength(2))
    notify(2, { dataset: 'memory_sources' })
    await waitFor(() => expect(observerLastEventId.value).toBe('2'))
    await act(async () => finish(original('뒤늦게 도착한 원문')))
    expect(view.queryByText('뒤늦게 도착한 원문')).toBeNull()
    host.compare = async () => original('새로 확인한 원문')
    click('출처 다시 읽기')
    await view.findByText('새로 확인한 원문')
    expect(view.getByRole('heading', { name: '부두 개방' })).toBe(statement)
    expect(log.askedPeriods()).toEqual(['WINDOW_24H'])
    expect(host.requests).toEqual([])
  } finally { await close() }
})

it('rereads writer health without interrupting a live search and revalidates real changes before showing or sending them', async () => {
  const { notify, close } = liveUpdates()
  const health = { dataset: 'dashboard_observation', topic: 'keeper_memory_health', keeper: 'han' }
  let release!: () => void
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    resetRouterForTests(MEMORY_ANALYSIS_PATH)
    const { view, host, log, click } = openWorld()
    await view.findByRole('link', { name: '세계 보기' })
    await waitFor(() => expect(resourceCache.observe('kn:memory:world').value.kind).toBe('value'))
    host.world = { ...host.world, writers: { errorCount: 1, warnCount: 0, keepers: [] } }
    notify(1, health)
    await waitFor(() => expect(resourceCache.observe('kn:memory:world').value).toMatchObject({
      kind: 'value', stale: false, data: { world: { writers: { errorCount: 1 } } },
    }))
    act(() => { navigate(WORLD_LIVE_PATH) })
    await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
    click('기억 찾기')
    const search = view.getByRole('searchbox') as HTMLInputElement
    expect(document.activeElement).toBe(search)
    fireEvent.change(search, { target: { value: 'r2' } })
    const source = () => view.queryByRole('link', { name: /월드 메모리에서 열기/ })
    const original = source()!
    expect(original.getAttribute('href')).toBe(worldMemoryEventHref(2))
    notify(2, health)
    await waitFor(() => expect(observerLastEventId.value).toBe('2'))
    expect(source()).toBe(original)
    expect(document.activeElement).toBe(search)
    expect(log.operations).toEqual(['WorldMemoryDiffReadsQuery', 'WorldReaderQuery'])

    host.holdHistory = new Promise<void>(resolve => { release = resolve })
    log.changes = [...log.changes, change(3, '항로 변경')]
    host.revision = log.observedRev = 3
    notify(3, { dataset: 'world_memory' })
    await waitFor(() => expect(log.operations).toEqual(['WorldMemoryDiffReadsQuery', 'WorldReaderQuery', 'WorldReaderQuery']))
    expect(source()).toBeNull()
    expect(view.queryByText('부두 개방')).toBeNull()
    expect(document.activeElement).toBe(search)
    fireEvent.submit(view.getByRole('textbox').closest('form')!)
    expect(host.requests).toEqual([])
    release()
    await view.findByRole('button', { name: /· 월드 메모리 · 3건/ })
    expect(source()?.getAttribute('href')).toBe(original.getAttribute('href'))
    expect(view.getByRole('searchbox')).toBe(search)
    expect(search.value).toBe('r2')
    expect(document.activeElement).toBe(search)
    click('지금 해설')
    await view.findByText('사관의 답변')
    expect(host.requests[0]?.evidence).toEqual([{ kind: 'memory', seq: 2 }])
    log.changes = log.changes.filter(row => row.seq !== 2)
    notify(4, { dataset: 'world_memory' })
    await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
    expect(source()).toBeNull()
    expect(view.queryByText('사관의 답변')).toBeNull()
    expect(view.getByRole('button', { name: '지금 해설' })).toHaveProperty('disabled', true)
    click('최신 기록 따라가기')
    expect(source()?.getAttribute('href')).toBe(worldMemoryEventHref(3))
  } finally {
    release?.()
    await close()
  }
})

it.each([
  ['personal', { dataset: 'dashboard_observation', topic: 'personal_keepers', scope: 'workspace' }],
  ['operator', { type: 'runtime_config_changed', ts_unix: 1_700_000_100 }],
] as const)('retires sources on a %s Keeper reader change even at the same ledger revision', async (kind, notice) => {
  const { notify, close } = liveUpdates()
  let release!: () => void
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const { view, host, log, click } = openWorld()
    await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
    click('기억 찾기')
    if (kind === 'operator') {
      fireEvent.change(view.getByRole('combobox', { name: '기억 범위' }), { target: { value: 'current' } })
    }
    await view.findByRole('heading', { name: '부두 개방' })
    click('분류 읽기')
    await view.findByText('분류 원문')
    click('지금 해설')
    await view.findByText('사관의 답변')
    const search = view.getByRole('searchbox')
    search.focus()
    const pending = new Promise<void>(resolve => { release = resolve })
    if (kind === 'personal') host.holdHistory = pending
    else host.holdWorld = pending
    host.world = { claims: [] }
    log.changes = []
    notify(1, notice)
    await waitFor(() => expect(observerLastEventId.value).toBe('1'))
    await waitFor(() => expect(view.queryByRole('link', { name: /월드 메모리에서 열기/ })).toBeNull())
    expect(view.queryByText('부두 개방')).toBeNull()
    expect(view.queryByText('분류 원문')).toBeNull()
    expect(view.queryByText('사관의 답변')).toBeNull()
    expect(document.activeElement).toBe(search)
    fireEvent.submit(view.getByRole('textbox').closest('form')!)
    expect(host.requests).toHaveLength(1)
    if (kind === 'personal') {
      await waitFor(() => expect(log.askedPeriods()).toEqual(['WINDOW_24H', 'WINDOW_24H']))
      expect(host.maps).toEqual([])
    } else {
      await waitFor(() => expect(host.maps).toEqual([{ includeWriters: false }, { includeWriters: false }]))
      expect(log.askedPeriods()).toEqual(['WINDOW_24H'])
    }
    release()
    await view.findByRole('button', { name: /· 월드 메모리 · 0건/ })
    expect(view.getByRole('button', { name: '분류 읽기' })).toBeTruthy()
    expect(view.queryByText('부두 개방')).toBeNull()
    expect(view.getByRole('button', { name: '지금 해설' })).toHaveProperty('disabled', true)
    expect(document.activeElement).toBe(search)
  } finally {
    release?.()
    await close()
  }
})

it('counts only matching arrivals, blocks changes on the last read and keeps a later session decision over a slow receipt', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const { notify, close } = liveUpdates()
  let release!: () => void
  let saved!: (response: Response) => void
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const first = { claimId: 'wf-1', claim: '부두 공사', updatedSeq: 1 }
    const { view, host, click } = openWorld({ initial: { claims: [first], myReviews: [mark(1)] } })
    const title = await view.findByRole('heading', { name: '부두 공사' })
    const choice = view.getByRole('combobox', { name: '내 표시로 거르기' })
    fireEvent.change(choice, { target: { value: 'UNREVIEWED' } })
    host.holdWorld = new Promise<void>(resolve => { release = resolve })
    host.world = {
      claims: [first, { claimId: 'wf-2', claim: '등불 점검', updatedSeq: 2 }, { claimId: 'wf-3', claim: '운항표', updatedSeq: 3 }],
      myReviews: [mark(1), mark(2, 'CHECKED', 1), mark(3)],
    }
    host.revision = 3
    notify(1, { dataset: 'world_memory', impact: 'added_only' })
    await view.findByText(/마지막 조회 .*갱신 중/)
    click('이 판 확인')
    expect(host.writes).toEqual([])
    release()
    fireEvent.click(await view.findByRole('button', { name: '새 결과 1건 보기' }))
    expect(view.getByRole('button', { name: /운항표/ })).toBeTruthy()
    expect(view.queryByRole('button', { name: /등불 점검/ })).toBeNull()
    expect(view.getByRole('heading', { name: '부두 공사' })).toBe(title)
    host.review = () => new Promise(resolve => { saved = resolve })
    click('나중에 보기')
    await waitFor(() => expect(host.writes).toHaveLength(1))
    fireEvent.change(choice, { target: { value: 'ALL' } })
    click(/운항표/)
    host.world = { ...host.world, myReviews: [mark(1, 'CHECKED', 2), mark(2, 'CHECKED', 1), mark(3)] }
    click('다시 읽기')
    await view.findByRole('button', { name: /부두 공사.*확인함/ })
    await act(async () => saved(receipt(mark(1, 'LATER', 1))))
    expect(view.getByRole('heading', { name: '운항표' })).toBeTruthy()
    expect(view.getByRole('button', { name: '나중에 보기', pressed: false })).toBeTruthy()
    click(/부두 공사.*확인함/)
    expect(view.getByRole('button', { name: '이 판 확인', pressed: true })).toBeTruthy()
    expect(host.writes).toHaveLength(1)
    expect(host.requests).toEqual([])
  } finally {
    release?.()
    saved?.(receipt(mark(1, 'LATER', 1)))
    await close()
  }
})

it('restores the keyboard row by key after permission checks without selecting it or substituting its neighbour', async () => {
  resetRouterForTests(MEMORY_HISTORY_PATH)
  const { notify, close } = liveUpdates()
  let finish!: () => void
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const { host, view, log } = openWorld()
    const first = await view.findByRole('button', { name: /부두 공사.*r1/ })
    const search = view.getByRole('searchbox')
    first.focus()
    const recheck = async (event: number) => {
      host.holdHistory = new Promise<void>(resolve => { finish = resolve })
      notify(event, { dataset: 'world_memory' })
      await waitFor(() => expect(view.queryByRole('list', { name: '기록 목록' })).toBeNull())
      expect(document.activeElement).toBe(view.getByRole('group', { name: '기록 검색 결과' }))
      expect(view.queryByText('부두 공사')).toBeNull()
      finish()
      await view.findByRole('heading', { name: '부두 개방' })
    }
    log.changes = [...log.changes, change(3, '항로 변경')]
    host.revision = log.observedRev = 3
    await recheck(1)
    expect(document.activeElement).toBe(view.getByRole('button', { name: /부두 공사.*r1/, pressed: false }))
    log.changes = log.changes.filter(row => row.seq !== 1)
    await recheck(2)
    expect(document.activeElement).toBe(search)
    expect(view.queryByRole('button', { name: /부두 공사.*r1/ })).toBeNull()
    expect(host.requests).toEqual([])
  } finally {
    finish?.()
    await close()
  }
})

it('keeps the same document and draft through a confirmed addition and blocks questions until the read completes', async () => {
  const { notify, close } = liveUpdates()
  let finish!: () => void
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const { host, view, log, click } = openWorld()
    fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
    const heading = view.getByRole('heading', { name: '부두 개방' })
    const input = view.getByRole('textbox')
    input.focus()
    fireEvent.change(input, { target: { value: '지금도 열려 있어?' } })
    host.holdHistory = new Promise<void>(resolve => { finish = resolve })
    log.changes = [...log.changes, claimChange({ seq: 3, at: '2026-12-02T09:04:00Z',
      kind: 'ADDED', claimId: 'another', claim: '다른 항구 공사' })]
    log.observedRev = 3
    notify(1, { dataset: 'world_memory', impact: 'added_only' })
    await view.findByText(/마지막 조회 .*갱신 중/)
    await waitFor(() => expect(log.operations).toHaveLength(2))
    expect(view.getByRole('heading', { name: '부두 개방' })).toBe(heading)
    expect(document.activeElement).toBe(input)
    expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', true)
    fireEvent.submit(input.closest('form')!)
    expect(host.requests).toEqual([])
    finish()
    await view.findByRole('button', { name: /· 월드 메모리 · 3건/ })
    expect(view.getByRole('heading', { name: '부두 개방' })).toBe(heading)
    expect(document.activeElement).toBe(input)
    expect(input).toHaveProperty('value', '지금도 열려 있어?')
    const queue = within(view.getByRole('list', { name: '기록 목록' }))
    expect(queue.queryByRole('button', { name: /다른 항구 공사/ })).toBeNull()
    const search = view.getByRole('searchbox')
    fireEvent.change(search, { target: { value: '개방' } })
    expect(view.queryByRole('button', { name: /새 결과/ })).toBeNull()
    fireEvent.change(search, { target: { value: '공사' } })
    expect(view.getByRole('button', { name: '새 결과 1건 보기' })).toBeTruthy()
    fireEvent.change(search, { target: { value: '' } })
    click('새 변경 1건 보기')
    expect(queue.getAllByRole('button')[0]?.textContent).toContain('다른 항구 공사')
    expect(view.getByRole('heading', { name: '부두 개방' })).toBe(heading)
    expect(view.getByRole('textbox')).toBe(input)
    click('물어보기')
    await view.findByText('사관의 답변')
    expect(host.requests[0]?.evidence).toEqual([{ kind: 'memory', seq: 2 }])
    // Retention can remove a visible change without an edit to the shared fact.
    log.changes = log.changes.filter(change => change.seq !== 2)
    notify(2, { dataset: 'world_memory', impact: 'added_only' })
    await waitFor(() => expect(heading.isConnected).toBe(false))
    expect(view.queryByText('사관의 답변')).toBeNull()
    expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', true)
  } finally {
    finish?.()
    await close()
  }
})

it('reveals only confirmed additions during a retry and admits the new row when opened from the map', async () => {
  const { notify, close } = liveUpdates()
  let finish!: () => void
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const { host, view, log, click } = openWorld()
    const room = /· 월드 메모리 · /
    fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
    const heading = view.getByRole('heading', { name: '부두 개방' })
    const add = (seq: number, claim: string) => {
      log.changes = [...log.changes, claimChange({ seq, claim, kind: 'ADDED', claimId: 'new-' + seq,
        at: `2026-12-02T09:0${seq}:00Z` })]
      log.observedRev = seq
      notify(seq - 2, { dataset: 'world_memory', impact: 'added_only' })
    }
    add(3, '북쪽 항구')
    await view.findByRole('button', { name: '새 변경 1건 보기' })
    host.historyOffline = true
    add(4, '남쪽 항구')
    await view.findByText(/마지막 조회 .*갱신 실패/)
    host.historyOffline = false
    host.holdHistory = new Promise<void>(resolve => { finish = resolve })
    click('다시 읽기')
    await view.findByText(/마지막 조회 .*갱신 중/)
    click('새 변경 1건 보기')
    const queue = within(view.getByRole('list', { name: '기록 목록' }))
    expect(queue.getAllByRole('button')[0]?.textContent).toContain('북쪽 항구')
    finish()
    await view.findByRole('button', { name: /· 월드 메모리 · 4건/ })
    expect(view.getByRole('heading', { name: '부두 개방' })).toBe(heading)
    expect(view.getByRole('button', { name: '새 변경 1건 보기' })).toBeTruthy()
    expect(queue.queryByText('남쪽 항구')).toBeNull()
    click(room)
    expect(view.getByRole('heading', { name: '남쪽 항구' })).toBeTruthy()
    expect(queue.getByRole('button', { name: /남쪽 항구/ }).getAttribute('aria-pressed')).toBe('true')
    expect(view.getByRole('button', { name: '← 이전 기록' })).toHaveProperty('disabled', false)
    expect(host.requests).toEqual([])
  } finally {
    finish?.()
    await close()
  }
})

it.each([
  ['ordinary update', { dataset: 'world_memory' }],
  ['unknown impact', { dataset: 'world_memory', impact: 'other' }],
  ['unknown dataset', { dataset: 'unrecognized-source' }],
  ['changed permission', { dataset: 'dashboard_observation', topic: 'personal_keepers', scope: 'workspace' }],
] as const)('does not let an addition conceal a %s, even while the earlier read is in flight', async (_, change) => {
  const { notify, close } = liveUpdates()
  let finish!: () => void
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const { host, view, log } = openWorld()
    fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
    const heading = view.getByRole('heading', { name: '부두 개방' })
    const search = view.getByRole('searchbox')
    search.focus()
    host.holdHistory = new Promise<void>(resolve => { finish = resolve })
    const addition = { dataset: 'world_memory', impact: 'added_only' }
    notify(1, addition)
    await waitFor(() => expect(log.operations).toHaveLength(2))
    expect(heading.isConnected).toBe(true)
    log.changes = []
    notify(2, change)
    notify(3, addition)
    await waitFor(() => expect(observerLastEventId.value).toBe('3'))
    await waitFor(() => expect(heading.isConnected).toBe(false))
    expect(view.queryByText('부두 개방')).toBeNull()
    expect(document.activeElement).toBe(search)
    finish()
    await view.findByRole('button', { name: /· 월드 메모리 · 0건/ })
    expect(view.queryByText('부두 개방')).toBeNull()
    expect(document.activeElement).toBe(search)
    expect(host.requests).toEqual([])
  } finally {
    finish?.()
    await close()
  }
})

it('keeps the draft, pending request and answer when the reader selects the same record again', async () => {
  const { view, host, click } = openWorld()
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  click('기억 찾기')
  const input = view.getByRole('textbox')
  const words = '지금 배를 댈 수 있을까?'
  fireEvent.change(input, { target: { value: words } })
  let respond!: (response: Response) => void
  host.answer = () => new Promise<Response>(resolve => { respond = resolve })
  click('물어보기')
  await waitFor(() => expect(host.requests).toHaveLength(1))
  click(/부두 개방.*r2/)
  expect(view.getByRole('textbox')).toBe(input)
  expect(input).toHaveProperty('value', words)
  await act(async () => { respond(reply('문을 열었습니다.')) })
  const answer = await view.findByText('문을 열었습니다.')
  click(/· 월드 메모리 · 2건/)
  expect(view.getByText('문을 열었습니다.')).toBe(answer)
  expect(host.requests).toHaveLength(1)
  click('← 이전 기록')
  expect(view.queryByText('문을 열었습니다.')).toBeNull()
  expect(view.getByRole('textbox')).toHaveProperty('value', '')
})

it('pins a historical change across a new reading and keeps a hypothetical separate from the real record', async () => {
  const { view, host, log, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  click('← 이전 기록')
  const href = worldMemoryEventHref(1)
  const source = () => view.getByRole('link', { name: /월드 메모리에서 열기/ }).getAttribute('href')
  expect(source()).toBe(href)
  log.changes = [...log.changes, change(3, '항로 변경')]
  log.observedRev = host.revision = 3
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 3건/ })
  expect(source()).toBe(href)
  fireEvent.click(view.getByRole('checkbox', { name: '가정해 보기' }))
  expect((view.getByRole('button', { name: '가상 장면 보기' }) as HTMLButtonElement).disabled).toBe(true)
  fireEvent.change(view.getByRole('textbox'), { target: { value: '공사가 늦어졌다면?' } })
  click('가상 장면 보기')
  await view.findByText('사관의 답변')
  expect(host.requests[0]?.mode).toBe('imagine')
  expect(host.requests[0]?.evidence).toEqual([{ kind: 'memory', seq: 1 }])
  expect(source()).toBe(href)
  click('최신 기록 따라가기')
  expect(source()).toBe(worldMemoryEventHref(3))
  // A question pins the record being followed, even though the last
  // explicit navigation was to follow. The visible button must resume it.
  fireEvent.change(view.getByRole('textbox'), { target: { value: '새 항로는 어디로 가?' } })
  log.changes = [...log.changes, change(4, '서쪽 항구')]
  log.observedRev = host.revision = 4
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 4건/ })
  expect(source()).toBe(worldMemoryEventHref(3))
  click('최신 기록 따라가기')
  expect(source()).toBe(worldMemoryEventHref(4))
  expect(view.getByRole('button', { name: '이 기록 고정' })).toBeTruthy()
  expect(view.getByRole('textbox')).toHaveProperty('value', '')
  log.changes = [...log.changes, change(5, '서쪽 항구 출항')]
  log.observedRev = host.revision = 5
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 5건/ })
  expect(source()).toBe(worldMemoryEventHref(5))
  expect(host.requests).toHaveLength(1)
  expect(log.faults).toEqual([])
})

it('cannot reopen a withdrawn claim by going back to a different memory view within the cache lifetime', async () => {
  resetRouterForTests(MEMORY_ANALYSIS_PATH)
  const { view, host, click, log } = openWorld()
  await view.findByRole('link', { name: '세계 보기' })
  await waitFor(() => expect(resourceCache.observe('kn:memory:world').value.kind).toBe('value'))
  act(() => { navigate(WORLD_LIVE_PATH) })
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  click('기억 찾기')
  fireEvent.change(view.getByRole('combobox', { name: '기억 범위' }), { target: { value: 'current' } })
  await view.findByRole('heading', { name: '부두 개방' })
  log.changes = []
  host.world = { claims: [{ claimId: 'wf-west', claim: '서쪽 정박지' }] }
  click('다시 읽기')
  await view.findByRole('button', { name: /서쪽 정박지/ })
  expect(log.operations).toEqual(['WorldMemoryDiffReadsQuery', 'WorldReaderQuery'])
  expect(host.maps).toEqual([{ includeWriters: true }, { includeWriters: false }, { includeWriters: false }])
  let release!: () => void
  host.holdHistory = host.holdWorld = new Promise<void>(resolve => { release = resolve })
  try {
    act(() => { navigate(MEMORY_ANALYSIS_PATH) })
    await view.findByRole('link', { name: '세계 보기' })
    expect(view.queryByText('부두 개방')).toBeNull()
  } finally {
    release()
  }
  await view.findByRole('heading', { name: '서쪽 정박지' })
  expect(host.requests).toEqual([])
})

it('binds a pinned report to the active edition without sending it as a claim', async () => {
  const { view, log, host, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  const read = (revision: number) => {
    log.changes = [change(1, '부두 공사'), change(2, '부두 개방')].map(row => ({
      ...row, currentRef: { claimId: row.claimId, revision, category: 'fact' },
    }))
    log.observedRev = host.revision = revision
    click('다시 읽기')
  }
  read(2)
  await view.findByText(/기록 당시 2판 · 현재도 같은 판/)
  click('← 이전 기록')
  await view.findByText(/당시 1판 · 현재 2판/)
  const stamp = { n: 1, revision: 1, current_revision: 2 }
  const answer = (memory_editions: unknown) => {
    host.answer = async () => Response.json({
      text: '공사 당시의 기록입니다.', sources: [1], selected: [1], runtime_id: 'host-model',
      selector_runtime_ids: [], reviewer_runtime_id: 'reader', memory_editions,
    })
    click('지금 해설')
  }
  for (const invalid of [[], [stamp, stamp], [{ ...stamp, current_revision: null }]]) {
    answer(invalid)
    await view.findByText(/화면의 판을 대조할 수 없습니다/)
    expect(view.queryByText('공사 당시의 기록입니다.')).toBeNull()
  }
  answer([stamp])
  const sources = await view.findByRole('list', { name: '해설의 근거' })
  expect(sources.textContent).toContain('당시 1판 · 현재 2판')
  expect(host.requests.at(-1)?.evidence).toEqual([{ kind: 'memory', seq: 1 }])
  expect(view.queryByText(/해설 서버가 대조한 판은 확인할 수 없습니다/)).toBeNull()
  read(3)
  await view.findByText(/당시 1판 · 현재 3판/)
  expect(view.queryByText('공사 당시의 기록입니다.')).toBeNull()
  expect(host.requests).toHaveLength(4)
  expect(log.faults).toEqual([])
})

it('compares two revisions of one memory, holds both across arrivals and refuses a missing revision', async () => {
  const { view, host, log, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  click('← 이전 기록')
  const unrelated = claimChange({
    at: '2026-12-02T09:04:00Z', seq: 4, revision: 23, claimId: 'wf-2', claim: '부두 공사',
  })
  log.changes = [...log.changes, change(3, '항로 변경'), unrelated]
  log.observedRev = host.revision = 4
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 4건/ })
  click('이후 변화 비교')
  const later = () => view.getByRole('link', { name: /후속 변경 원문/ }).getAttribute('href')
  const third = worldMemoryEventHref(3)
  expect(later()).toBe(third)
  click('변화 해설')
  await view.findByText(/두 변경을 모두 인용한 해설/)
  expect(view.queryByText('사관의 답변')).toBeNull()
  log.changes = [...log.changes, change(5, '등대 수리')]
  log.observedRev = host.revision = 5
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 5건/ })
  expect(later()).toBe(third)
  host.answer = async () => reply('공사 기록 뒤에 항로가 바뀌었습니다.', [1, 2])
  click('변화 해설')
  await view.findByText('공사 기록 뒤에 항로가 바뀌었습니다.')
  expect(view.getByText(/해설 서버가 대조한 판은 확인할 수 없습니다/)).toBeTruthy()
  expect(host.requests[1]).toMatchObject({ focus: 1, compare_to: 2 })
  expect(host.requests[1]?.evidence).toEqual([
    { kind: 'memory', seq: 1 },
    { kind: 'memory', seq: 3 },
  ])
  expect(JSON.stringify(host.requests)).not.toMatch(/wf-1|wf-2|등대 수리/)
  log.changes = log.changes.filter(row => row.seq !== 3)
  click('다시 읽기')
  await view.findByText(/비교하던 후속 변경을/)
  expect(view.queryByText('공사 기록 뒤에 항로가 바뀌었습니다.')).toBeNull()
  expect((view.getByRole('button', { name: '변화 해설' }) as HTMLButtonElement).disabled).toBe(true)
  click('변경 하나만 보기')
  expect(view.getByRole('link', { name: /월드 메모리에서 열기/ }).getAttribute('href'))
    .toBe(worldMemoryEventHref(1))
  expect(host.requests).toHaveLength(2)
  expect(log.faults).toEqual([])
})

it('steps through matches, skips intervening records and clears the filter on explicit follow', async () => {
  const { view, log, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  log.changes = [...log.changes, change(3, '부두 공사 종료'), change(4, '배 도착')]
  log.observedRev = 4
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 4건/ })
  const search = view.getByRole('searchbox')
  fireEvent.change(search, { target: { value: '공사' } })
  click(/부두 공사 종료.*r3/)
  click('← 이전 기록')
  expect(view.getByRole('heading', { name: '부두 공사' })).toBeTruthy()
  expect(view.getByRole('button', { name: '← 이전 기록' })).toHaveProperty('disabled', true)
  click('다음 기록 →')
  expect(view.getByRole('heading', { name: '부두 공사 종료' })).toBeTruthy()
  click('최신 기록 따라가기')
  expect(search).toHaveProperty('value', '')
  expect(view.getByRole('heading', { name: '배 도착' })).toBeTruthy()
})

it('finds a change beyond the first page and crosses claim ids only for a recorded replacement', async () => {
  const { view, host, log, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  const edge = (seq: number, id: string, successor: string) => addedEdge({
    seq, at: `2026-12-02T09:0${seq}:00Z`, fromFactId: `new-${id}`,
    replacement: { predecessorFactId: id, predecessorClaim: '부두 폐쇄', successorClaim: successor },
  })
  log.changes = [
    ...log.changes,
    claimChange({ seq: 3, revision: 2, claimId: 'pier', at: '2026-12-02T09:03:00Z',
      kind: 'RETRACTED', claim: '부두 폐쇄', actor: '정비반' }),
    edge(4, 'pier', '동쪽 문 개방'), edge(5, 'other', '다른 항구'),
    ...Array.from({ length: 9 }, (_, i) => claimChange({
      seq: 6 + i, claimId: `extra-${i}`, at: `2026-12-02T09:1${i}:00Z`,
      claim: `운항${i % 2 ? '\n' : '\u202f'}일지 ${i}`,
    })),
  ]
  log.observedRev = host.revision = 14
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 14건/ })
  const search = view.getByRole('searchbox', { name: '변경 목록 검색' })
  const find = (value: string) => fireEvent.change(search, { target: { value } })
  expect(view.queryByRole('button', { name: /정비반/ })).toBeNull()
  find('운항\u3000일지')
  click('기록 더 보기')
  const queue = within(view.getByRole('list', { name: '기록 목록' }))
  expect(queue.getAllByRole('button')).toHaveLength(9)
  const oldest = queue.getByRole('button', { name: /일지 0.*r6/ })
  find('운항  일지'.normalize('NFD'))
  expect(search).toHaveProperty('value', '운항  일지'.normalize('NFD'))
  expect(queue.getByRole('button', { name: /일지 0.*r6/ })).toBe(oldest)
  find('일지 운항')
  expect(view.queryByRole('list', { name: '기록 목록' })).toBeNull()
  find('R1')
  const first = within(view.getByRole('list', { name: '기록 목록' })).getAllByRole('button')
  expect(first).toHaveLength(1)
  expect(first[0]?.textContent).toContain('부두 공사')
  find('정비반'.normalize('NFD'))
  const origin = view.getByRole('button', { name: /부두 폐쇄.*r3/ })
  search.focus()
  fireEvent.keyDown(search, { key: 'ArrowDown', isComposing: true })
  expect(document.activeElement).toBe(search)
  fireEvent.keyDown(search, { key: 'ArrowDown' })
  expect(document.activeElement).toBe(origin)
  fireEvent.click(origin)
  expect(view.getByRole('button', { name: '← 이전 기록' })).toHaveProperty('disabled', true)
  expect(view.getByRole('button', { name: '다음 기록 →' })).toHaveProperty('disabled', true)
  expect(view.queryByRole('button', { name: /후속 기억 · 다른 항구/ })).toBeNull()
  click('후속 기억 · 동쪽 문 개방')
  expect(view.getByRole('heading', { name: '동쪽 문 개방' })).toBeTruthy()
  click('r3 검색 결과로 돌아가기')
  expect(document.activeElement).toBe(origin)
  expect(search).toHaveProperty('value', '정비반'.normalize('NFD'))
  expect(view.getByRole('heading', { name: '부두 폐쇄' })).toBeTruthy()
  find('외부로 나가지 않을 검색어')
  expect(view.queryByRole('list', { name: '기록 목록' })).toBeNull()
  expect(view.getByRole('link', { name: /월드 메모리에서 열기/ }).getAttribute('href'))
    .toBe(worldMemoryEventHref(3))
  click('후속 기억 · 동쪽 문 개방')
  expect(host.requests).toHaveLength(0)
  click('지금 해설')
  await view.findByText('사관의 답변')
  expect(host.requests[0]?.evidence).toEqual([{ kind: 'memory', seq: 4 }])
  expect(JSON.stringify(host.requests)).not.toMatch(/검색어|다른 항구/)
  find('r3')
  click(/부두 폐쇄.*r3/)
  log.changes = log.changes.filter(row => row.seq === 3 || row.seq === 5)
  click('다시 읽기')
  await view.findByText(/이 기간의 기록에서는 후속 기억을 확인할 수 없습니다/)
  expect(view.queryByRole('button', { name: /후속 기억/ })).toBeNull()
  search.focus()
  find('')
  expect(document.activeElement).toBe(search)
  expect(within(view.getByRole('list', { name: '기록 목록' })).getAllByRole('button')).toHaveLength(2)
  expect(log.faults).toEqual([])
})

it('reads long-standing claims and their actual conflicts outside the period without silently rebinding a draft', async () => {
  const { view, host, click } = openWorld()
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  const rule = { claimId: 'wf-old', revision: 6, claim: '봄에는 야간 입항을 멈춘다', supportingKeepers: ['ivy'] }
  const exception = { claimId: 'wf-other', revision: 2, claim: '봄에도 야간 입항을 허용한다' }
  host.world = {
    claims: [rule, exception, { claimId: 'wf-separate', claim: '선박 점검' }],
    edges: [{ fromFactId: exception.claimId, toFactId: rule.claimId, kind: 'CONTRADICTS', createdSeq: 1 }],
  }
  click('다시 읽기')
  const scope = view.getByRole('combobox', { name: '기억 범위' })
  fireEvent.change(scope, { target: { value: 'current' } })
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 3건/ }))
  expect(host.requests).toHaveLength(0)
  expect(view.getByRole('heading', { name: rule.claim })).toBeTruthy()
  click(/충돌 · 봄에도/)
  expect(view.getByRole('heading', { name: exception.claim })).toBeTruthy()
  fireEvent.change(view.getByRole('searchbox', { name: '현재 기억 검색' }), { target: { value: 'ivy' } })
  const queue = within(view.getByRole('list', { name: '기록 목록' }))
  fireEvent.click(queue.getByRole('button', { name: /봄에는 야간 입항을 멈춘다.*6판/ }))
  const input = view.getByRole('textbox')
  fireEvent.change(input, { target: { value: '서로 다른 기록이 있어?' } })
  host.answer = async () => reply('두 문장이 충돌합니다.', [1, 2], [1, 2])
  click('물어보기')
  await view.findByText('두 문장이 충돌합니다.')
  expect(host.requests[0]?.evidence).toEqual([
    { kind: 'memory', fact_id: 'wf-old', revision: 6 },
    { kind: 'memory', fact_id: 'wf-other', revision: 2 },
  ])
  host.world = { ...host.world, claims: [rule, { ...exception, revision: 3, claim: '밤에만 허용한다' }] }
  click('다시 읽기')
  await view.findByRole('button', { name: /충돌 · 밤에만 허용한다/ })
  expect(view.queryByText('두 문장이 충돌합니다.')).toBeNull()
  expect((view.getByRole('button', { name: '물어보기' }) as HTMLButtonElement).disabled).toBe(true)
  click(/질문 대상 변경 · 봄에는/)
  host.world = { claims: [{ ...rule, revision: 7, claim: '바뀐 규정' }] }
  click('다시 읽기')
  await view.findByRole('heading', { name: '바뀐 규정' })
  expect(view.queryByText('두 문장이 충돌합니다.')).toBeNull()
  expect((view.getByRole('button', { name: '물어보기' }) as HTMLButtonElement).disabled).toBe(true)
  click(/질문 대상 변경 · 바뀐 규정/)
  expect((view.getByRole('textbox') as HTMLTextAreaElement).value).toBe('서로 다른 기록이 있어?')
  expect(host.requests).toHaveLength(1)
  fireEvent.change(scope, { target: { value: 'changes' } })
  expect((view.getByRole('button', { name: '물어보기' }) as HTMLButtonElement).disabled).toBe(true)
  const question = view.getByRole('textbox')
  question.focus()
  fireEvent.change(question, { target: { value: '' } })
  expect(document.activeElement).toBe(question)
  await view.findByRole('heading', { name: '부두 개방' })
  expect(document.activeElement).toBe(question)
  expect(view.getByRole('button', { name: '최신 기록 따라가기' })).toBeTruthy()
  expect(host.requests).toHaveLength(1)
})

it('traces a current revision on demand, never sends original Keeper statements to the guide and drops stale reads', async () => {
  const { host, view, click } = openWorld()
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  const choice = { claimId: 'wf-a', claim: '썰물 때 작은 배만 입항', revision: 4, supportingKeepers: ['ivy'] }
  const other = { claimId: 'wf-b', claim: '다른 항만', revision: 4 }
  // An equal updatedSeq is ordered by identity, including across refreshes.
  host.world = { claims: [other, choice] }
  click('다시 읽기')
  fireEvent.change(view.getByRole('combobox', { name: '기억 범위' }), { target: { value: 'current' } })
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  await view.findByRole('heading', { name: choice.claim })
  expect(host.comparisons).toEqual([])
  const original = '동쪽 부두에서 본 원문'
  const response = (factId: string, revision: number) => Response.json({ data: { workspaceMemoryLedger: {
    status: 'AVAILABLE', worldProposal: { factId, revision, commonClaim: null, proposers: [
      { keeperId: 'ivy', complete: false, members: [
        { disposition: { kind: 'CLAIM' }, sourceState: 'PRESENT', currentClaim: original },
        { disposition: { kind: 'EXCLUDED' }, sourceState: 'ABSENT', currentClaim: null },
        { disposition: { kind: 'CONFLICT' }, sourceState: 'UNAVAILABLE', currentClaim: null },
      ] },
    ] },
  } } })
  host.compare = async () => response(choice.claimId, choice.revision)
  click('제안 출처 대조')
  const sources = within(await view.findByRole('region', { name: '제안 출처' }))
  expect(host.comparisons).toEqual([{ factId: 'wf-a', revision: 4 }])
  expect(sources.getByText(original)).toBeTruthy()
  expect(sources.getByText(/확인할 수 없는 출처/)).toBeTruthy()
  expect(sources.getByText(/저장소에 이 원문이 없습니다/)).toBeTruthy()
  expect(sources.getByText(/원문 저장소를 읽지 못했습니다/)).toBeTruthy()
  expect(host.requests).toHaveLength(0)
  fireEvent.change(view.getByRole('textbox'), { target: { value: '입항 기준은?' } })
  click('물어보기')
  await view.findByText('사관의 답변')
  expect(host.requests[0]?.evidence).toEqual([{ kind: 'memory', fact_id: 'wf-a', revision: 4 }])
  expect(JSON.stringify(host.requests)).not.toContain(original)
  host.compare = async () => response(choice.claimId, 3)
  click('출처 다시 읽기')
  await view.findByText(/제안 자료를 확인할 수 없습니다/)
  expect(view.queryByText(original)).toBeNull()
  let finish!: (response: Response) => void
  host.compare = () => new Promise(resolve => { finish = resolve })
  click('출처 다시 읽기')
  await waitFor(() => expect(host.comparisons).toHaveLength(3))
  click(/다른 항만.*4판/)
  await view.findByRole('heading', { name: other.claim })
  await act(async () => finish(response(choice.claimId, 4)))
  expect(view.queryByText(original)).toBeNull()
  expect(host.requests).toHaveLength(1)
})

it('rereads only an open comparison of the same revision and ignores a previous account’s reply', async () => {
  const { host, view, click } = openWorld()
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  host.world = { claims: [{ claimId: 'wf-one', revision: 1, claim: '입항', supportingKeepers: ['ivy'] }] }
  click('다시 읽기')
  fireEvent.change(view.getByRole('combobox', { name: '기억 범위' }), { target: { value: 'current' } })
  const digest = within(view.getByRole('region', { name: '현재 장면' }))
  fireEvent.click(await digest.findByRole('button', { name: /입항.*ivy/ }))
  const result = () => Response.json({ data: { workspaceMemoryLedger: {
    status: 'AVAILABLE', worldProposal: { factId: 'wf-one', revision: 1, commonClaim: '정리한 문장', proposers: [
      { keeperId: 'ivy', complete: true, members: [
        { disposition: { kind: 'CLAIM' }, sourceState: 'PRESENT', currentClaim: '보호된 원문' },
      ] },
    ] },
  } } })
  host.compare = async () => result()
  click('제안 출처 대조')
  await view.findByText('정리한 문장')
  expect(view.getByText('보호된 원문')).toBeTruthy()
  let finish!: (response: Response) => void
  host.compare = () => new Promise(resolve => { finish = resolve })
  act(() => { resourceCache.invalidateTopic('world_memory') })
  await waitFor(() => expect(view.queryByText('보호된 원문')).toBeNull())
  click('다시 읽기')
  await waitFor(() => expect(host.comparisons).toHaveLength(2))
  expect(host.comparisons[1]).toEqual({ factId: 'wf-one', revision: 1 })
  expect(view.queryByText('보호된 원문')).toBeNull()
  await act(async () => finish(result()))
  await view.findByText('보호된 원문')
  const first = host.world
  host.world = { state: 'MISSING' }
  click('다시 읽기')
  await view.findByText(/기억을 읽지 못했습니다. 다시 읽기/)
  expect(view.queryByText('보호된 원문')).toBeNull()
  expect(view.queryByText('정리한 문장')).toBeNull()
  expect(host.comparisons).toHaveLength(2)
  host.world = first
  click('다시 읽기')
  await waitFor(() => expect(host.comparisons).toHaveLength(3))
  expect(host.comparisons[2]).toEqual({ factId: 'wf-one', revision: 1 })
  expect(view.queryByText('보호된 원문')).toBeNull()
  await act(async () => finish(result()))
  await view.findByText('보호된 원문')
  click('출처 닫기')
  const button = view.getByRole('button', { name: '제안 출처 대조' })
  expect(document.activeElement).toBe(button)
  expect(view.queryByText('정리한 문장')).toBeNull()
  act(() => { resourceCache.invalidateTopic('world_memory') })
  await waitFor(() => expect(view.queryByRole('button', { name: '제안 출처 대조' })).toBeNull())
  click('다시 읽기')
  fireEvent.click(await view.findByRole('button', { name: '제안 출처 대조' }))
  await waitFor(() => expect(host.comparisons).toHaveLength(4))
  act(() => {
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ accountId: 'other', role: 'worker' })
  })
  await act(async () => finish(result()))
  await view.findByRole('button', { name: /· Board · 1건/ })
  expect(view.queryByText('보호된 원문')).toBeNull()
  expect(view.queryByText('정리한 문장')).toBeNull()
  expect(host.comparisons).toHaveLength(4)
  expect(host.requests).toHaveLength(0)
})

it('reads other changes without discarding or silently redirecting an unfinished question', async () => {
  const { view, host, log, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  const words = '개방은 확정인가요?'
  const question = () => view.getByRole('textbox')
  const submit = () => view.getByRole('button', { name: '물어보기' })
  fireEvent.change(question(), { target: { value: words } })
  click('← 이전 기록')
  expect(view.getByRole('heading', { name: '부두 공사' })).toBeTruthy()
  expect(question()).toHaveProperty('value', words)
  expect(submit()).toHaveProperty('disabled', true)
  fireEvent.submit(question().closest('form')!)
  expect(host.requests).toEqual([])
  click('원래 기록으로')
  expect(view.getByRole('heading', { name: '부두 개방' })).toBeTruthy()
  expect(submit()).toHaveProperty('disabled', false)
  click('← 이전 기록')
  log.changes = log.changes.filter(row => row.seq === 1)
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 1건/ })
  expect(view.queryByRole('button', { name: '원래 기록으로' })).toBeNull()
  expect(view.queryByText(/부두 개방|r2에 쓰던/)).toBeNull()
  expect(question()).toHaveProperty('value', words)
  expect(submit()).toHaveProperty('disabled', true)
  click(/질문 대상 변경 · 부두 공사/)
  expect(host.requests).toEqual([])
  click('물어보기')
  await view.findByText('사관의 답변')
  expect(host.requests).toHaveLength(1)
  expect(host.requests[0]).toMatchObject({ question: words, evidence: [{ kind: 'memory', seq: 1 }] })
})

it('retains a whole-range draft on opening a row until the reader explicitly changes its subject', async () => {
  const { view, host, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  click('기억 전체 선택')
  const words = '이번 주에 어떤 변화가 있었어요?'
  const submit = () => view.getByRole('button', { name: '물어보기' })
  fireEvent.change(view.getByRole('textbox'), { target: { value: words } })
  click(/부두 공사.*r1/)
  expect(view.getByRole('heading', { name: '부두 공사' })).toBeTruthy()
  expect(view.getByRole('textbox', { name: /변경 전체/ })).toHaveProperty('value', words)
  expect(submit()).toHaveProperty('disabled', true)
  fireEvent.submit(submit().closest('form')!)
  expect(host.requests).toEqual([])
  click('원래 기록으로')
  expect(view.getByRole('button', { name: '기억 전체 선택', pressed: true })).toBeTruthy()
  expect(submit()).toHaveProperty('disabled', false)
  click(/부두 개방.*r2/)
  expect(submit()).toHaveProperty('disabled', true)
  click(/질문 대상 변경 · 부두 개방/)
  expect(host.requests).toEqual([])
  click('물어보기')
  await view.findByText('사관의 답변')
  expect(host.requests).toHaveLength(1)
  expect(host.requests[0]).toMatchObject({ question: words, evidence: [{ kind: 'memory', seq: 2 }] })
  expect(host.requests[0]?.memory_range).toBeUndefined()
})

it('requires the same evidence and exact period for a collection even when the range label stays the same', async () => {
  const { view, host, log, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  click('기억 전체 선택')
  const question = view.getByRole('textbox')
  fireEvent.change(question, { target: { value: '이 범위에서 어떻게 바뀌었나요?' } })
  const submit = () => view.getByRole('button', { name: '물어보기' })
  const refresh = async (count: number) => {
    click('다시 읽기')
    const label = log.missingEvidence > 0 ? '확인 ' : ''
    await view.findByRole('button', { name: new RegExp('· 월드 메모리 · ' + label + count + '건') })
    expect(view.getByRole('textbox')).toBe(question)
  }
  await refresh(2)
  expect(submit()).toHaveProperty('disabled', false)
  for (const changeRange of [
    () => { log.now = '2026-12-02T10:00:00.375Z' },
    () => { log.missingEvidence = 1 },
    () => { log.changes = [...log.changes, change(3, '다른 입구')]; log.observedRev = 3 },
    () => { log.changes = [change(2, '부두 개방'), change(3, '다른 입구'), change(4, '새 부두')]; log.observedRev = 4 },
  ]) {
    changeRange()
    await refresh(log.changes.length)
    expect(submit()).toHaveProperty('disabled', true)
    fireEvent.submit(question.closest('form')!)
    expect(host.requests).toEqual([])
    click(/질문 대상 변경 · 최근 .* 변경 전체/)
    expect(submit()).toHaveProperty('disabled', false)
  }
  host.answer = async () => reply('검토한 범위', [1], [1], ['selector'])
  click('물어보기')
  await view.findByText('검토한 범위')
  expect(host.requests).toHaveLength(1)
  expect(host.requests[0]?.evidence.map(row => row.seq)).toEqual([4, 3, 2])
  expect(host.requests[0]?.memory_range).toMatchObject({ to_unix: Date.parse(log.now) / 1000, missing_evidence: 1 })
})

it('offers the selected memory range alone, keeps search local and confirms a change of range', async () => {
  const { host, log, click, view } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  const words = '공사 중일 때는 어땠어?'
  fireEvent.change(view.getByRole('textbox'), { target: { value: words } })
  click('기억 전체 선택')
  expect(view.getByRole('button', { name: '기억 전체 선택', pressed: true })).toBeTruthy()
  expect(view.getByRole('textbox', { name: /변경 전체/ })).toHaveProperty('value', words)
  fireEvent.change(view.getByRole('searchbox'), { target: { value: '개방' } })
  expect(within(view.getByRole('list', { name: '기록 목록' })).getAllByRole('button')).toHaveLength(1)
  expect(host.requests).toHaveLength(0)
  host.answer = async () => reply('조회한 공사 기록', [2], [2], ['selector'])
  click('물어보기')
  await view.findByText('조회한 공사 기록')
  expect(host.requests[0]?.focus).toBeNull()
  expect(host.requests[0]?.evidence).toEqual([{ kind: 'memory', seq: 2 }, { kind: 'memory', seq: 1 }])
  expect(host.requests[0]?.memory_range).toEqual({
    from_unix: Date.parse('2026-12-01T10:00:00Z') / 1000, to_unix: Date.parse(log.now) / 1000, missing_evidence: 0,
  })
  log.now = '2026-12-02T10:01:02.375Z'
  log.missingEvidence = 1
  fireEvent.click(view.getByRole('radio', { name: '7일' }))
  expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', true)
  expect(view.queryByText('조회한 공사 기록')).toBeNull()
  fireEvent.click(await view.findByRole('button', { name: '질문 대상 변경 · 최근 7일 변경 전체' }))
  click('물어보기')
  await view.findByText('조회한 공사 기록')
  expect(host.requests[1]?.memory_range).toEqual({
    from_unix: Date.parse('2026-11-25T10:01:02.375Z') / 1000, to_unix: Date.parse(log.now) / 1000, missing_evidence: 1,
  })
  expect(host.requests[1]?.incomplete).toEqual(['memory'])
  const answer = within(view.getByRole('region', { name: '세계 해설' })).getByRole('article')
  expect(answer.textContent).toContain('원문 근거 누락 1건')
  let release!: () => void
  host.holdWorld = new Promise<void>(resolve => { release = resolve })
  const target = { name: '질문 대상 변경 · 현재 공유 기억 전체' }
  try {
    fireEvent.change(view.getByRole('combobox', { name: '기억 범위' }), { target: { value: 'current' } })
    await waitFor(() => expect(host.maps).toEqual([{ includeWriters: false }]))
    expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', true)
    expect(view.queryByRole('button', target)).toBeNull()
    expect(view.getByRole('textbox')).toHaveProperty('value', words)
    expect(view.queryByText('조회한 공사 기록')).toBeNull()
    expect(host.requests).toHaveLength(2)
  } finally { release() }
  fireEvent.click(await view.findByRole('button', target))
  host.answer = async () => reply('현재에는 개방', [1], [1], ['selector'])
  click('물어보기')
  await view.findByText('현재에는 개방')
  expect(host.requests[2]?.question).toBe(words)
  expect(host.requests[2]?.focus).toBeNull()
  expect(host.requests[2]?.memory_range).toBeUndefined()
  expect(host.requests[2]?.incomplete).toEqual([])
  expect(host.requests[2]?.evidence).toEqual([{ kind: 'memory', fact_id: 'wf-1', revision: 1 }])
  expect(host.requests).toHaveLength(3)
})

it('pins only the chosen changes, without sending the filter or claiming a complete period', async () => {
  const { host, log, click, view } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  log.changes = [...log.changes, change(3, '부두 공사 종료')]
  log.observedRev = 3
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 3건/ })
  const search = view.getByRole('searchbox')
  fireEvent.change(search, { target: { value: '공사' } })
  fireEvent.change(view.getByRole('textbox'), { target: { value: '두 기록의 차이는?' } })
  click('검색 결과 2건 선택')
  fireEvent.change(search, { target: { value: '개방' } })
  expect(view.getByRole('textbox', { name: /검색 결과 2건/ })).toHaveProperty('value', '두 기록의 차이는?')
  const chosen = within(view.getByRole('list', { name: '질문에 선택한 기억' }))
  fireEvent.click(chosen.getByRole('button', { name: /r1/ }))
  expect(view.getByRole('heading', { name: '부두 공사' })).toBeTruthy()
  expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', true)
  click('원래 기록으로')
  expect(view.getByRole('textbox', { name: /검색 결과 2건/ })).toHaveProperty('value', '두 기록의 차이는?')
  log.changes = [...log.changes, change(4, '새 공사 일정')]
  log.observedRev = 4
  log.now = '2026-12-02T10:03:00Z'
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 4건/ })
  expect(host.requests).toEqual([])
  host.answer = async () => reply('시작과 종료', [1, 2], [1, 2], ['selector'])
  click('물어보기')
  await view.findByText('시작과 종료')
  expect(host.requests).toHaveLength(1)
  const asked = host.requests[0]!
  expect(asked).toMatchObject({ focus: null, memory_matches: 2 })
  expect(asked.evidence).toEqual([{ kind: 'memory', seq: 3 }, { kind: 'memory', seq: 1 }])
  expect(asked.memory_range).toBeUndefined()
  expect(JSON.stringify(asked)).not.toContain('공사')
  fireEvent.change(view.getByRole('textbox'), { target: { value: '한 번 더 확인해 줘' } })
  log.changes = log.changes.filter(row => row.seq !== 1)
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 3건/ })
  expect(view.getByRole('button', { name: '물어보기' })).toHaveProperty('disabled', true)
  fireEvent.submit(view.getByRole('textbox').closest('form')!)
  expect(host.requests).toHaveLength(1)
  click('검색 결과 1건 선택')
  host.answer = async () => reply('개방을 알렸습니다.', [1], [1], ['selector'])
  click('물어보기')
  await view.findByText('개방을 알렸습니다.')
  expect(host.requests[1]?.evidence).toEqual([{ kind: 'memory', seq: 2 }])
  expect(host.requests[1]?.question).toBe('한 번 더 확인해 줘')
})

it('keeps other identifiers out of a filtered question but still includes its recorded objection', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const { host, click, view } = openWorld({ revision: 6, initial: {
    claims: [
      { claimId: 'lookalike', revision: 2, updatedSeq: 5, claim: 'task-10 승인이 끝났다.', supportingKeepers: ['artist'] },
      { claimId: 'prefixed', revision: 1, updatedSeq: 4, claim: 'subtask-1을 보류했다.' },
      { claimId: 'chosen', revision: 3, updatedSeq: 3, claim: 'task-10에 이어 TASK-1을 승인했다.', supportingKeepers: ['art'] },
      { claimId: 'against', revision: 1, updatedSeq: 2, claim: '승인은 철회됐다.' },
    ],
    edges: [{ fromFactId: 'against', toFactId: 'chosen', kind: 'CONTRADICTS', createdSeq: 6 }],
  } })
  const field = await view.findByRole('searchbox', { name: '현재 기억 검색' })
  const find = (value: string) => fireEvent.change(field, { target: { value } })
  await view.findByRole('heading', { name: 'task-10 승인이 끝났다.' })
  find('ART')
  const queue = within(view.getByRole('list', { name: '기록 목록' }))
  expect(queue.getByRole('button').textContent).toContain('TASK-1을 승인했다.')
  find('task-1')
  fireEvent.click(queue.getByRole('button'))
  click('AI에 질문')
  click('검색 결과 1건 선택')
  host.answer = async () => reply('승인 기록에 이견이 있습니다.', [1, 2], [1, 2], ['selector'])
  click('지금 해설')
  await view.findByText('승인 기록에 이견이 있습니다.')
  const asked = host.requests[0]!
  expect(asked.memory_matches).toBe(1)
  expect(asked.evidence).toEqual([
    { kind: 'memory', fact_id: 'chosen', revision: 3 },
    { kind: 'memory', fact_id: 'against', revision: 1 },
  ])
  expect(JSON.stringify(asked)).not.toContain('task-1')
})

it('keeps a filtered reader question grounded in its matches, with direct objections and no review data', async () => {
  resetRouterForTests(ROUTE.knowledgeMemory)
  const { host, click, view } = openWorld({ revision: 4, initial: {
    claims: [
      { claimId: 'a', revision: 4, updatedSeq: 3, claim: '야간 출입 허용' },
      { claimId: 'b', revision: 2, updatedSeq: 2, claim: '밤에는 출입 금지' },
      { claimId: 'c', revision: 1, updatedSeq: 1, claim: '주차장 공사' },
    ],
    edges: [{ fromFactId: 'b', toFactId: 'a', kind: 'CONTRADICTS', createdSeq: 4 }],
    myReviews: [mark(1), mark(2), mark(3, 'LATER', 1)],
  } })
  const filter = await view.findByRole('combobox', { name: '내 표시로 거르기' })
  fireEvent.change(filter, { target: { value: 'LATER' } })
  click('AI에 질문')
  click('검색 결과 1건 선택')
  expect(host.requests).toEqual([])
  const selected = within(view.getByRole('list', { name: '질문에 선택한 기억' }))
  expect(selected.getAllByRole('button')).toHaveLength(2)
  expect(selected.getByRole('button', { name: /직접 연결.*충돌.*밤에는 출입 금지/ })).toBeTruthy()
  host.answer = async () => reply('연결 자료에만 기댄 답', [2], [1, 2], ['selector'])
  click('지금 해설')
  await view.findByRole('alert')
  expect(view.queryByText('연결 자료에만 기댄 답')).toBeNull()
  const asked = host.requests[0]!
  expect(asked.memory_matches).toBe(1)
  expect(asked.evidence).toEqual([
    { kind: 'memory', fact_id: 'a', revision: 4 },
    { kind: 'memory', fact_id: 'b', revision: 2 },
  ])
  expect(JSON.stringify(asked)).not.toContain('LATER')
  expect(host.writes).toEqual([])
  host.answer = async () => reply('두 기록이 엇갈립니다.', [1, 2], [1, 2], ['selector'])
  click('지금 해설')
  await view.findByText('두 기록이 엇갈립니다.')
  click('기억 전체 선택')
  expect(view.getByRole('button', { name: '기억 전체 선택', pressed: true })).toBeTruthy()
  expect(host.requests).toHaveLength(2)
})

it('separates a reviewed memory from the citation and rejects review outside the selected set', async () => {
  const { host, click, view } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  click('기억 전체 선택')
  const answer = (selected: number[]) => Response.json({
    text: '처음에는 공사 중이었습니다.', selected, sources: [2], reviewed_memory: [1],
    runtime_id: 'host-model', selector_runtime_ids: ['selector'], reviewer_runtime_id: 'reviewer',
  })
  host.answer = async () => answer([1, 2])
  click('지금 해설')
  fireEvent.click(await view.findByText('AI 해설 및 근거 검토'))
  const cited = within(view.getByRole('list', { name: '해설의 근거' }))
  const checked = within(await view.findByRole('list', { name: '인용 외에 검토한 기억' }))
  expect(cited.getByRole('link').getAttribute('href'))
    .toBe(worldMemoryReplyHref({ factId: 'wf-1', revision: 1, updatedSeq: 1 }))
  expect(checked.getByRole('link').getAttribute('href'))
    .toBe(worldMemoryReplyHref({ factId: 'wf-1', revision: 2, updatedSeq: 2 }))
  expect(view.queryByRole('button', { name: '근거 2 지도에서 보기' })).toBeNull()
  host.answer = async () => answer([2])
  click('지금 해설')
  await view.findByRole('alert')
  expect(view.queryByRole('list', { name: '해설의 근거' })).toBeNull()
  expect(view.queryByText('처음에는 공사 중이었습니다.')).toBeNull()
})

it('anchors an in-progress question to its post and requires an explicit change after an edit or withdrawal', async () => {
  const { board, view, host, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· Board · 1건/ }))
  const words = '이 시간에 탈 수 있어?'
  const input = view.getByRole('textbox')
  fireEvent.change(input, { target: { value: words } })
  board.posts.unshift(fakePost('next', { title: '새 공지', createdAtIso: '2026-12-28T05:00:00Z' }))
  click('다시 읽기')
  await view.findByRole('button', { name: /· Board · 2건/ })
  expect(view.getByRole('textbox', { description: /배 시간/ })).toBe(input)
  expect(view.getByRole('link', { name: /Board에서 열기/ }).getAttribute('href')).toContain('/open')
  click('물어보기')
  await view.findByText('사관의 답변')
  expect(host.requests[0]).toMatchObject({ question: words, evidence: [{ title: '배 시간' }] })
  const original = board.posts.findIndex(p => p.postId === 'open')
  board.posts[original] = fakePost('open', { title: '배 시간 수정' })
  click('다시 읽기')
  await view.findByRole('heading', { name: '배 시간 수정' })
  expect(view.queryByText('사관의 답변')).toBeNull()
  expect((view.getByRole('button', { name: '물어보기' }) as HTMLButtonElement).disabled).toBe(true)
  fireEvent.submit(input.closest('form')!)
  expect(host.requests).toHaveLength(1)
  click(/질문 대상 변경 · 배 시간 수정/)
  expect((view.getByRole('button', { name: '물어보기' }) as HTMLButtonElement).disabled).toBe(false)
  expect((input as HTMLTextAreaElement).value).toBe(words)
  board.posts.splice(original, 1)
  click('다시 읽기')
  await view.findByRole('button', { name: /· Board · 1건/ })
  expect(view.queryByText(/배 시간 수정/)).toBeNull()
  expect((input as HTMLTextAreaElement).value).toBe(words)
  click(/질문 대상 변경 · 새 공지/)
  click('물어보기')
  await waitFor(() => expect(host.requests).toHaveLength(2))
  expect(host.requests[1]).toMatchObject({ question: words, evidence: [{ title: '새 공지' }] })
  expect(JSON.stringify(host.requests[1])).not.toMatch(/배 시간|오후에 출항/)
})

it('withholds unreviewed text and citations outside the selected evidence', async () => {
  const { view, host, click } = openWorld()
  await view.findByRole('button', { name: /· Board · 1건/ })
  await view.findByRole('button', { name: /· Goal · 2건/ })
  host.answer = async () => Response.json({ text: '검토 전', sources: [1], runtime_id: 'host-model', selected: [1] })
  click('지금 해설')
  await view.findByText(/검토한 해설을 확인/)
  expect(view.queryByText('검토 전')).toBeNull()
  host.answer = async () => reply('선택 밖', [2], [1], ['selector'])
  click('지금 해설')
  await view.findByText(/기록의 출처를 확인/)
  expect(view.queryByText('선택 밖')).toBeNull()
  for (const code of ['conflict', 'workspace_mismatch']) {
    const error = `refusal-분기-${code}`
    host.answer = async () => Response.json({ error, code }, { status: 409 })
    click('지금 해설')
    await view.findByText(error)
    expect(view.queryByRole('list', { name: '해설의 근거' })).toBeNull()
  }
  host.answer = async () => Response.json({ error: 'invalid evidence', code: 'invalid_request' }, { status: 400 })
  click('지금 해설')
  await view.findByText(/화면을 새로고침하고 다시 선택/)
  expect(view.queryByRole('list', { name: '해설의 근거' })).toBeNull()
})

it.each([
  { olderTasks: 0, unreadableTask: true },
  { olderTasks: 7, unreadableTask: false },
  { olderTasks: 7, unreadableTask: true },
])('keeps the Task window separate from a row that could not be read ($olderTasks, $unreadableTask)', async inputs => {
  const { view, host, click } = openWorld(inputs)
  await view.findByRole('button', { name: /· Task · .*2건/ })
  await view.findByRole('button', { name: /· Goal · 2건/ })
  const cast = within(await view.findByRole('group', { name: '활동 중인 Keeper' }))
  fireEvent.click(await cast.findByRole('button', { name: /han/ }))
  click('지금 해설')
  await waitFor(() => expect(host.requests).toHaveLength(1))
  const sent = host.requests[0]!
  expect(sent.incomplete).toEqual(['task'])
  expect(sent.outside_view).toEqual(inputs.olderTasks ? [{ kind: 'task', read_gap: inputs.unreadableTask }] : undefined)
  expect(sent.evidence.map(row => row.ref)).toEqual([undefined, 'task-2', 'goal-1'])
})

it('keeps older listed posts in the square and reports only real gaps to the guide', async () => {
  const { view, host, board, click } = openWorld()
  await view.findByRole('button', { name: /· Board · 1건/ })
  board.posts.unshift(
    ...Array.from({ length: 12 }, (_, i) => fakePost('hidden-' + i, { visibility: i % 2 ? 'DIRECT' : 'UNLISTED' })),
    fakePost('new-public', { visibility: 'PUBLIC', title: '도착 예정', createdAtIso: '2026-12-28T05:00:00Z' }),
  )
  click('다시 읽기')
  fireEvent.click(await view.findByRole('button', { name: /· Board · 2건/ }))
  click('지금 해설')
  await view.findByText('사관의 답변')
  expect(host.requests[0]?.evidence).toMatchObject([{ kind: 'board', state: 'public', title: '도착 예정' }])
  expect(host.requests[0]?.incomplete).not.toContain('board')
  expect(host.requests[0]?.outside_view).toBeUndefined()
  board.posts.push(...Array.from({ length: 12 }, (_, i) => fakePost('earlier-' + i)))
  click('다시 읽기')
  const place = within(view.getByRole('region', { name: '장소 기록' }))
  const older = await place.findByRole('link', { name: 'Board에서 이전 글 보기' })
  expect(older.getAttribute('href')).toBe('#' + ROUTE.knowledgeBoard)
  click('지금 해설')
  await waitFor(() => expect(host.requests[1]?.incomplete).toContain('board'))
  expect(host.requests[1]?.outside_view).toEqual([{ kind: 'board', read_gap: false }])
  expect(host.requests[1]?.evidence).toEqual(host.requests[0]?.evidence)
  board.unreadableSources = ['COMMENTS']
  click('다시 읽기')
  await view.findByRole('button', { name: /· Board · 확인/ })
  expect(place.getByRole('link', { name: 'Board에서 이전 글 보기' }).getAttribute('href')).toBe('#' + ROUTE.knowledgeBoard)
  click('지금 해설')
  await waitFor(() => expect(host.requests[2]?.incomplete).toEqual(['board']))
  expect(host.requests[2]?.outside_view).toEqual([{ kind: 'board', read_gap: true }])
  expect(host.requests[2]?.evidence).toEqual(host.requests[1]?.evidence)
  expect(board.faults).toEqual([])
})

it('sends only a visible post and its last reply, and withdraws the answer with the post', async () => {
  const { view, host, board, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· Board · 1건/ }))
  click('지금 해설')
  await view.findByText('사관의 답변')
  expect(board.faults).toEqual([])
  expect(host.requests[0]?.evidence).toMatchObject([{ kind: 'board', text: expect.stringContaining('오후에 출항') }])
  expect(JSON.stringify(host.requests)).not.toMatch(/기존 시간|비공개 편지|목록 밖 편지/)
  board.posts.pop()
  click('다시 읽기')
  await view.findByRole('button', { name: /· Board · 0건/ })
  expect(view.queryByText('사관의 답변')).toBeNull()
  expect(view.queryByText('배 시간')).toBeNull()
})

it('marks missing relation texts as a gap even with a current map and a successful log read', async () => {
  const { host, view, log, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  log.changes = [addedEdge({ seq: 3, at: '2026-12-02T09:05:00Z', fromFactId: 'wf-1' })]
  log.observedRev = host.revision = 3
  click('다시 읽기')
  const district = within(view.getByRole('region', { name: '장소 기록' }))
  await district.findByText(/관계 1건은 기록 당시의 두 문장을 확인할 수 없습니다/)
  expect(district.queryByText('부두 개방')).toBeNull()
  // The old selection is gone. A new relation must not silently take
  // its place as the subject of the reader's question.
  expect((view.getByRole('button', { name: '지금 해설' }) as HTMLButtonElement).disabled).toBe(true)
  expect(host.requests).toEqual([])
  click(/r3 ·/)
  click('지금 해설')
  await waitFor(() => expect(host.requests[0]?.incomplete).toContain('memory'))
  expect(host.requests[0]?.evidence).toEqual([{ kind: 'memory', seq: 3 }])
})

it('reads only the requested memory scope and accepts a history while the map is still in flight', async () => {
  const { view, host, log, click } = openWorld({ revision: 3 })
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  expect(host.maps).toEqual([])
  click('기억 찾기')
  await view.findByRole('heading', { name: '부두 개방' })
  const scope = view.getByRole('combobox', { name: '기억 범위' })
  let release!: () => void
  host.holdWorld = new Promise<void>(resolve => { release = resolve })
  host.world = { claims: [{ claimId: 'wf-1', revision: 3, claim: '현재 항구' }] }
  try {
    fireEvent.change(scope, { target: { value: 'current' } })
    await waitFor(() => expect(host.maps).toEqual([{ includeWriters: false }]))
    fireEvent.change(scope, { target: { value: 'changes' } })
    const selected = await view.findByRole('heading', { name: '부두 개방' })
    await act(async () => release())
    expect(view.getByRole('heading', { name: '부두 개방' })).toBe(selected)
    expect(view.queryByText('현재 항구')).toBeNull()
    click('지금 해설')
    await view.findByText('사관의 답변')
    expect(host.requests[0]?.evidence).toEqual([{ kind: 'memory', seq: 2 }])
    expect(log.askedPeriods()).toEqual(['WINDOW_24H'])
  } finally { release() }
})

it('can still read current claims when the log fails, and a missing log does not report zero', async () => {
  const { view, host, log, click } = openWorld()
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  log.unavailable = 'log unavailable'
  host.world = { claims: [
    { claimId: 'old', claim: '이전 항구', revision: 12, updatedSeq: 8 },
    { claimId: 'wf-1', claim: '부두 개방', revision: 1, updatedSeq: 18 },
  ] }
  click('다시 읽기')
  await view.findByRole('button', { name: /· 월드 메모리 · 확인 불가/ })
  expect(view.queryByText('부두 개방')).toBeNull()
  fireEvent.change(view.getByRole('combobox', { name: '기억 범위' }), { target: { value: 'current' } })
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  click('기억 찾기')
  await view.findByRole('heading', { name: '부두 개방' })
  expect(host.maps).toEqual([{ includeWriters: false }])
  expect(log.askedPeriods()).toEqual(['WINDOW_24H', 'WINDOW_24H'])
  expect(log.faults).toEqual([])
})

it('never turns a missing store or failed ledger into a zero and rejects invented sources', async () => {
  const { view, host, log, click } = openWorld({ ledger: false })
  await view.findByRole('button', { name: /· 월드 메모리 · 2건/ })
  log.storeState = 'MISSING'
  log.changes = []
  click('다시 읽기')
  host.answer = async () => reply('지어낸 답', [90], [1], ['selector'])
  await view.findByRole('button', { name: /· 월드 메모리 · 확인 불가/ })
  await view.findByRole('button', { name: /· Candle · 확인 불가/ })
  await view.findByRole('button', { name: /· Board · 1건/ })
  click('지금 해설')
  await view.findByText(/이 장면에 없는 기록/)
  const kinds = host.requests.flatMap(item => item.evidence.map(row => row.kind))
  expect(kinds).toContain('board')
  expect(kinds).not.toContain('memory')
  expect(kinds).not.toContain('candle')
  expect(host.requests[0]?.incomplete).toEqual(expect.arrayContaining(['candle', 'memory']))
  expect(view.queryByText('지어낸 답')).toBeNull()
})

it('keeps on-demand Curator classifications outside the World evidence and question', async () => {
  const { view, host, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· 월드 메모리 · 2건/ }))
  click('분류 읽기')
  await view.findByText('따로 읽은 분류')
  expect(host.requests).toHaveLength(0)
  click('지금 해설')
  await view.findByText('사관의 답변')
  expect(host.requests[0]?.evidence).toHaveLength(1)
  expect(JSON.stringify(host.requests[0])).not.toMatch(/따로 읽은 분류|분류 원문|group-id/)
  click('전체 장면')
  expect(view.queryByText('따로 읽은 분류')).toBeNull()
})

it('measures a milli-Candle against the first reading without rounding a large balance', async () => {
  const { view, host, click } = openWorld()
  fireEvent.click(await view.findByRole('button', { name: /· Candle · 유통/ }))
  host.balance = '9007199254740993001'
  click('다시 읽기')
  const district = within(view.getByRole('region', { name: '장소 기록' }))
  await district.findByText(/첫 관측 대비 유통량 \+0\.001/)
  click('지금 해설')
  await view.findByText('사관의 답변')
  expect(host.requests[0]?.evidence).toMatchObject([{ kind: 'candle', text: expect.stringContaining('+0.001') }])
})

it('drops a late model response on a session change and lets members visit without access to model calls', async () => {
  const { view, host, click } = openWorld()
  let release!: (response: Response) => void
  host.answer = () => new Promise<Response>(resolve => { release = resolve })
  await view.findByRole('button', { name: /· Board · 1건/ })
  click('지금 해설')
  await waitFor(() => expect(host.requests).toHaveLength(1))
  act(() => {
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ accountId: 'other', role: 'worker' })
  })
  await act(async () => { release(reply('이전 관리자의 답')) })
  await view.findByRole('button', { name: /· Board · 1건/ })
  expect(view.queryByText('이전 관리자의 답')).toBeNull()
  expect(view.queryByRole('button', { name: '지금 해설' })).toBeNull()
  expect(view.queryByRole('textbox')).toBeNull()
})

it('makes the narration preview record list keyboard-focusable with an accessible name', async () => {
  const { view } = openWorld()
  await view.findByRole('button', { name: /· Board · 1건/ })
  const summary = view.getByText(/해설 서버에 보낼 기록 \d+건/)
  const details = summary.closest('details')!
  details.open = true
  fireEvent(details, new Event('toggle'))
  const previewList = await view.findByRole('list', { name: '해설 서버에 보낼 기록 목록' })
  expect(previewList.tagName).toBe('OL')
  expect(previewList.tabIndex).toBe(0)
  expect(previewList.getAttribute('role')).toBeNull()
})
