import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { mutationOutbox } from '../../core/mutation-outbox'
import { recordMeasurement } from './goal-measurement-entry'
import { proofRevision } from './goal-read-evidence'
import { resourceCache } from '../../core/resource-cache'
import { READ_ONLY_DECISION_LOCKED } from '../../lib/gate-approval-labels'
import { ROUTE } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { inboxPendingCount, refreshPendingHitl, resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { gqlDashboardGateData, gqlKeeperAsksListData } from '../../test-support/gate-graphql'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { keeperToolApprovalsData } from '../../test-support/keeper-tool-approvals'
import { GoalsTab } from '../../test-support/ready-goals-tab'
import { renderInShell as render } from '../../test-support/relay-shell'
import { routed } from '../../test-support/routed-screen'
import { stillClock } from '../../test-support/still-clock'
import { refreshWorkflowsGraphql } from '../lanes/workflows-tab-reads'
import { goalsTabOperation, refreshGoalList } from './goals-tab-reads'
import { inboxGoalsRead } from './inbox-goals'
import { InboxTab } from './inbox-tab'

type Fixture = Record<string, unknown>

const revision = 'rev-current'

const idle: Fixture = { __typename: 'GoalCompletionIdle', idle: true }

const nodeId = (goalId: string) => btoa(`Goal:${goalId}`)

function verdict(goalId: string): Fixture {
  return {
    requestId: `vr-${goalId}`,
    verificationRunId: `vrun-${goalId}`,
    verificationRun: { __typename: 'GoalVerificationReviewRunUnavailable', reason: 'ABSENT' },
    actor: 'verifier-a',
    evidence: { __typename: 'EvidenceUnresolvable', reference: `Rows of ${goalId} counted` },
    recordedAt: '2026-12-08T01:30:00Z',
    criterion: {
      revision,
      title: `Goal ${goalId}`,
      procedure: 'Count the rows',
      measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' },
    },
  }
}

const proven = (goalId: string, provenAt = '2026-12-08T01:30:00Z'): Fixture => ({
  __typename: 'GoalProofProven',
  timing: { __typename: 'GoalConfirmationAwaitingTiming', creationToProofSeconds: 60, provenAt },
  verdict: verdict(goalId),
})

const confirmed = (goalId: string): Fixture => ({
  __typename: 'GoalHumanConfirmed',
  operatorId: 'operator-kim',
  confirmedAt: '2026-12-08T02:00:00Z',
  timing: { __typename: 'GoalConfirmationCompletedTiming', creationToProofSeconds: 60, proofToConfirmationSeconds: 1800 },
  verdict: verdict(goalId),
})

type Phase = 'EXECUTING' | 'PAUSED' | 'AWAITING_CONFIRMATION' | 'COMPLETED'

function goal(goalId: string, phase: Phase, completion: Fixture) {
  return {
    __typename: 'Goal',
    id: nodeId(goalId),
    goalId,
    criterionRevision: revision,
    title: `Goal ${goalId}`,
    measure: { __typename: 'GoalDoneWhenMeasure', condition: 'Ready' },
    procedure: 'Count the rows',
    dueDate: null,
    priority: 1,
    phase: { kind: phase, resumePhase: phase === 'PAUSED' ? 'EXECUTING' : null },
    lastReviewNote: null,
    createdAt: '2026-12-07T00:00:00Z',
    updatedAt: '2026-12-07T00:00:00Z',
    pushedToOperator: null,
    criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
    verification: { __typename: 'GoalVerificationRecord', goalId, completion },
    linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: 0, archived: 0 },
    tasks: [],
    pendingApprovalCount: 0,
    activity: { __typename: 'GoalActivityUnavailable', unavailable: true, detail: 'No activity' },
    measurement: { __typename: 'GoalMeasurementNotRecorded', criterionRevision: revision },
  }
}

const unreadableStore: Fixture = {
  __typename: 'GoalStoreUnavailable',
  reason: 'UNREADABLE',
  field: null,
  file: 'goals.json',
  mirror: { status: 'MIRROR_ABSENT', goalCount: null },
  resetStep: 'INSPECT_PATH',
}

/**
 * Answers every read of the Goals tab, the Inbox and the Shell, and each confirmation with `answer`. A reply is
 * made when it is asked for, and `hold` says what it waits for before it leaves.
 */
function serve(
  goals: readonly ReturnType<typeof goal>[],
  answer: () => Fixture,
  { hold = () => null, storeReadable = () => true, areAway = () => false, fullAnswer }: {
    readonly fullAnswer?: () => Fixture
    readonly hold?: (operation: string) => Promise<void> | null
    readonly storeReadable?: () => boolean
    /** Whether the server fails to answer for the Goals of both lists. */
    readonly areAway?: () => boolean
  } = {},
) {
  const confirmations: unknown[] = []
  const planning = (listed: readonly Fixture[]) =>
    ({ planning: storeReadable() ? { __typename: 'PlanningSnapshot', goals: listed } : unreadableStore })
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input) === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    if (String(input).endsWith('/mcp')) {
      const { id } = JSON.parse(String(init?.body))
      return Response.json({ jsonrpc: '2.0', id, result: {} })
    }
    const asked = parseGraphqlRequest(input, init)
    const reply = async (data: unknown) => {
      const made = Response.json({ data })
      if (asked) await hold(asked.op)
      return made
    }
    if (areAway() && (asked?.op === 'GoalsTabGoalsQuery' || asked?.op === 'InboxGoalsQuery')) {
      return Response.json({ error: 'the Goals are away' }, { status: 503 })
    }
    switch (asked?.op) {
      case 'GoalsTabGoalsQuery': return reply({ goals: fullAnswer?.() ?? { __typename: 'GoalsSnapshot', goals } })
      case 'InboxGoalsQuery':
        return reply(planning(goals.filter(({ phase }) => phase.kind === 'AWAITING_CONFIRMATION')))
      case 'WorkflowsTabQuery': return reply(planning(goals))
      case 'KeeperToolApprovalsQuery': return reply(keeperToolApprovalsData())
      case 'KeeperAsksOpenQuery': return reply(gqlKeeperAsksListData())
      case 'DashboardGateQuery': return reply(gqlDashboardGateData())
      case 'GoalsTabReadsVerificationRequestsQuery':
        return reply({
          verificationRequests: {
            total: 0,
            truncated: false, backlogError: null, backlogRecovery: null,
            awaitingUnresolvedTotal: 0, unreadableTotal: 0, requests: [],
          },
        })
      case 'GoalConfirmMutation':
        confirmations.push(asked.vars)
        return reply({ confirmGoal: answer() })
      default: return Response.json({ failures: [] })
    }
  }))
  return confirmations
}

const screenProps = () => ({ onNavigate: vi.fn(), onInspect: vi.fn() })

/** A press is taken once the card has stood this long, in milliseconds. */
const SETTLED = 500

async function openGoalsTab(goalId: string) {
  const clock = stillClock()
  const view = render(routed(GoalsTab, { subroute: 'goals', entityId: goalId, ...screenProps() }))
  await view.findByRole('region', { name: '목표 최종 완료 확인' })
  const section = () => view.getByRole('region', { name: '목표 최종 완료 확인' })
  const button = () => within(section()).queryByRole('button', { name: '최종 완료 확정' })
  const press = async () => {
    await waitFor(() => expect(button()).toMatchObject({ disabled: false }))
    clock.pass(SETTLED)
    fireEvent.click(button()!)
  }
  return { view, section, button, press }
}

async function openInbox(waiting: number) {
  const clock = stillClock()
  resetRouterForTests(ROUTE.workInbox)
  const view = render(routed(InboxTab, { subroute: 'inbox', ...screenProps() }))
  const rows = () => [...view.container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
  await waitFor(() => expect(rows()).toHaveLength(waiting))
  const row = (title: string) => rows().find((candidate) => candidate.textContent?.includes(title))
  const button = () => {
    const control = view.getByRole('button', { name: '최종 완료 확정' })
    if (!(control instanceof HTMLButtonElement)) throw new Error('Expected the confirmation button')
    return control
  }
  const press = (after = SETTLED) => {
    clock.pass(after)
    fireEvent.click(button())
  }
  const detail = () => view.container.querySelector<HTMLElement>('.md-detail')!
  const over = () => view.queryByTestId('inbox-over')
  return { view, rows, row, button, press, detail, over }
}

/** The Inbox reads its Goals again, as it does when the server says they changed. */
const rereadInbox = () => act(async () => {
  inboxGoalsRead.invalidate()
  await inboxGoalsRead.refresh('sse')
})

/** Another screen's read of the Goals ends, with an answer the server made earlier. */
function goalsTabReads(...goals: readonly Fixture[]) {
  act(() => {
    getRelayEnvironment().commitPayload(goalsTabOperation, { goals: { __typename: 'GoalsSnapshot', goals } })
  })
}

function gate() {
  let open!: () => void
  const opened = new Promise<void>((resolve) => { open = resolve })
  return { open, opened }
}

beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  resourceCache.clearAll()
  resetShellStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  vi.unstubAllGlobals()
  mutationOutbox.clearAll()
  resourceCache.clearAll()
})

describe('confirming a proven Goal', () => {
  it.each(['inbox', 'goals'])('only unblocks the proof actually read by %s, even with a stationary clock', async source => {
    const now = vi.spyOn(Date, 'now').mockReturnValue(1_780_000_000_000)
    const started = gate()
    const response = gate()
    let stalled = true
    const rows = [goal('g', 'AWAITING_CONFIRMATION', proven('g'))]
    const sent = serve(rows, () => { throw new Error('unexpected mutation') }, {
      hold: () => { started.open(); return stalled ? response.opened : null },
    })
    const request = {
      domain: 'goal' as const, actionKind: 'goal_confirm', targetId: 'g',
      expectedRevision: proofRevision({ criterionRevision: revision, requestId: 'vr-g', verificationRunId: 'vrun-g' }),
      payload: { decision: 'confirm' },
    }
    const send = vi.fn(async () => ({
      ok: false as const, error: { kind: 'network' as const, status: null, code: null, message: 'lost', retryable: true },
    }))
    const refresh = () => source === 'inbox' ? inboxGoalsRead.refresh('manual') : refreshGoalList('manual')
    try {
      await mutationOutbox.submit(request, send)
      const read = refresh()
      await started.opened
      await mutationOutbox.submit({ ...request, confirmRetry: true }, send)
      stalled = false
      response.open()
      await read
      expect(await mutationOutbox.submit(request, send)).toMatchObject({ outcome: 'blocked_reconciling' })
      for (const different of [
        [], [goal('other', 'AWAITING_CONFIRMATION', proven('other'))],
        [goal('g', 'AWAITING_CONFIRMATION', proven('other'))],
      ]) {
        rows.splice(0, rows.length, ...different)
        await refresh()
        expect(await mutationOutbox.submit(request, send)).toMatchObject({ outcome: 'blocked_reconciling' })
      }
      rows.splice(0, rows.length, goal('g', 'AWAITING_CONFIRMATION', proven('g')))
      await refresh()
      expect(send).toHaveBeenCalledTimes(2)
      expect(sent).toHaveLength(0)
      expect(await mutationOutbox.submit(request, send)).toMatchObject({ outcome: 'reconciling' })
      expect(send).toHaveBeenCalledTimes(3)
    } finally {
      response.open()
      mutationOutbox.clearAll()
      now.mockRestore()
    }
  })

  const measure = () => recordMeasurement('g', {
    action: 'measure', criterion_revision: revision, observed_value: '1', evidence: 'note:count',
  }, { base_path: '/repo', masc_root: '/repo/.masc' })
  const measurements = () => vi.mocked(globalThis.fetch).mock.calls.filter(([url]) => String(url).endsWith('/mcp'))

  it('rechecks the full Goal for a lost measurement from the Inbox itself', async () => {
    const fullList = gate()
    const confirmations = serve([goal('g', 'AWAITING_CONFIRMATION', proven('g'))], () =>
      ({ __typename: 'GoalConfirmationFailed', detail: 'changed' }),
    { hold: op => op === 'GoalsTabGoalsQuery' ? fullList.opened : null })
    const inbox = await openInbox(1)
    fireEvent.click(inbox.row('Goal g')!)
    expect(await measure()).toMatchObject({ ok: false, error: { kind: 'decode' } })
    expect(measurements()).toHaveLength(1)
    expect(inbox.button().disabled).toBe(false)
    try {
      await act(async () => inbox.press())
      await waitFor(() => expect(inbox.detail().textContent).toContain('이전 요청 결과'))
      expect(confirmations).toHaveLength(0)
      expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(true)
    } finally {
      await act(async () => fullList.open())
    }
    await waitFor(() => expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(false))
    await waitFor(() => expect(inbox.button().disabled).toBe(false))
    await act(async () => inbox.press())
    await waitFor(() => expect(confirmations).toHaveLength(1))
    expect(confirmations[0]).toMatchObject({ input: { goalId: nodeId('g') } })
  })

  it.each(['g', 'other'])('checks the completed proof for %s after a lost answer leaves the Inbox empty', async proof => {
    const rows = [goal('g', 'AWAITING_CONFIRMATION', proven('g'))]
    const full = gate()
    const confirmations = serve(rows, () => {
      rows[0] = goal('g', 'COMPLETED', confirmed(proof))
      throw new TypeError('connection lost after commit')
    }, { hold: op => op === 'GoalsTabGoalsQuery' ? full.opened : null })
    const inbox = await openInbox(1)
    fireEvent.click(inbox.row('Goal g')!)
    try {
      await act(async () => inbox.press())
      await waitFor(() => expect(inbox.row('Goal g')).toBeUndefined())
      await waitFor(() => expect(vi.mocked(globalThis.fetch).mock.calls.some(
        ([url, init]) => parseGraphqlRequest(url, init)?.op === 'GoalsTabGoalsQuery',
      )).toBe(true))
      expect(confirmations).toHaveLength(1)
      expect(await measure()).toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
      expect(measurements()).toHaveLength(0)
    } finally {
      await act(async () => full.open())
    }
    if (proof === 'g') {
      await waitFor(() => expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(false))
      expect(await measure()).toMatchObject({ ok: false, error: { kind: 'decode' } })
      expect(measurements()).toHaveLength(1)
    } else {
      expect(await measure()).toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
      expect(measurements()).toHaveLength(0)
    }
    expect(confirmations).toHaveLength(1)
  })

  it('keeps a failed full read visible with a read-only retry after the waiting row disappears', async () => {
    const rows = [goal('g', 'AWAITING_CONFIRMATION', proven('g'))]
    const fullAnswer = vi.fn()
      .mockReturnValueOnce({ __typename: 'ApprovalQueueUnavailable', title: '검증', operatorDetail: 'ledger unavailable' })
      .mockReturnValueOnce({ __typename: 'GoalsSnapshot', goals: [] })
      .mockReturnValueOnce({ __typename: 'GoalsSnapshot', goals: [goal('g', 'COMPLETED', confirmed('another'))] })
      .mockImplementation(() => ({ __typename: 'GoalsSnapshot', goals: rows }))
    const confirmations = serve(rows, () => {
      rows[0] = goal('g', 'COMPLETED', confirmed('g'))
      throw new TypeError('lost answer')
    }, { fullAnswer })
    const inbox = await openInbox(1)
    fireEvent.click(inbox.row('Goal g')!)
    await act(async () => inbox.press())
    const notice = () => inbox.view.queryByTestId('inbox-goal-check')
    const retry = () => inbox.view.getByRole('button', { name: '목표 결과 다시 읽기' })
    await waitFor(() => expect(notice()?.textContent).toContain('ledger unavailable'))
    expect(inbox.row('Goal g')).toBeUndefined()
    for (const expected of [2, 3]) {
      await act(async () => { fireEvent.click(retry()) })
      await waitFor(() => expect(fullAnswer).toHaveBeenCalledTimes(expected))
      expect(notice()).not.toBeNull()
      expect(notice()?.textContent).not.toContain('ledger unavailable')
      expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(true)
    }
    await act(async () => { fireEvent.click(retry()) })
    await waitFor(() => expect(notice()).toBeNull())
    expect(fullAnswer).toHaveBeenCalledTimes(4)
    expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(false)
    expect(confirmations).toHaveLength(1)
    expect(measurements()).toHaveLength(0)
  })

  it('blocks a measurement while the Inbox rechecks a mismatched confirmation', async () => {
    const response = gate()
    let reviewing = false
    const confirmations = serve([goal('g', 'AWAITING_CONFIRMATION', proven('g'))], () => {
      reviewing = true
      return { __typename: 'GoalConfirmed', goal: { ...goal('g', 'COMPLETED', confirmed('g')), goalId: 'other' } }
    }, { hold: op => reviewing && op === 'InboxGoalsQuery' ? response.opened : null })
    const inbox = await openInbox(1)
    fireEvent.click(inbox.row('Goal g')!)
    try {
      await act(async () => inbox.press())
      await waitFor(() => expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(true))
      expect(confirmations).toHaveLength(1)
      expect(await measure()).toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
      expect(measurements()).toHaveLength(0)
    } finally {
      await act(async () => response.open())
    }
    await waitFor(() => expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(false))
    expect(await measure()).toMatchObject({ ok: false, error: { kind: 'decode' } })
    expect(measurements()).toHaveLength(1)
  })

  it.each(['another goal', 'another proof', 'still pending'])('does not apply a confirmation for %s', async mismatch => {
    const confirmations = serve(
      [goal('g', 'AWAITING_CONFIRMATION', proven('g'))],
      () => ({ __typename: 'GoalConfirmed', goal: goal(mismatch === 'another goal' ? 'other' : 'g',
        mismatch === 'still pending' ? 'AWAITING_CONFIRMATION' : 'COMPLETED',
        confirmed(mismatch === 'another proof' ? 'other' : 'g')) }),
    )
    const { section, press } = await openGoalsTab('g')
    await press()
    await waitFor(() => expect(mutationOutbox.isTargetReconciling('goal', 'g')).toBe(true))
    expect(confirmations).toHaveLength(1)
    expect(section().textContent).toContain('Rows of g counted')
    expect(shellToasts.value.some(toast => toast.tone === 'success')).toBe(false)
  })

  it('names the proof on the screen, and shows the Goal completed from the answer', async () => {
    const confirmations = serve(
      [goal('g', 'AWAITING_CONFIRMATION', proven('g'))],
      () => ({ __typename: 'GoalConfirmed', goal: goal('g', 'COMPLETED', confirmed('g')) }),
    )
    const { view, section, press } = await openGoalsTab('g')
    expect(section().textContent).toContain('Rows of g counted')
    await press()
    const confirmedBy = await view.findByTestId('goal-confirmed-by')
    expect(confirmedBy.textContent).toContain('operator-kim')
    expect(shellToasts.value.map(toast => toast.tone)).toEqual(['success'])
    expect(view.queryByRole('region', { name: '목표 최종 완료 확인' })).toBeNull()
    expect(confirmations).toEqual([{
      input: { goalId: nodeId('g'), criterionRevision: revision, requestId: 'vr-g', verificationRunId: 'vrun-g' },
    }])
  })

  it('keeps the proof and says why when the server refuses', async () => {
    serve(
      [goal('g', 'AWAITING_CONFIRMATION', proven('g'))],
      () => ({ __typename: 'GoalConfirmationFailed', detail: 'the Goal has another proof now' }),
    )
    const { section, button, press } = await openGoalsTab('g')
    await press()
    expect((await within(section()).findByRole('alert')).textContent).toContain('the Goal has another proof now')
    expect(shellToasts.value.map(toast => toast.tone)).toEqual(['error'])
    expect(section().textContent).toContain('Rows of g counted')
    expect(button()).toMatchObject({ disabled: false })
  })

  it('tells of a refusal that comes while another Goal is open, and keeps it with its own', async () => {
    const refusal = gate()
    serve(
      [goal('g', 'AWAITING_CONFIRMATION', proven('g')), goal('h', 'AWAITING_CONFIRMATION', proven('h'))],
      () => ({ __typename: 'GoalConfirmationFailed', detail: 'the Goal has another proof now' }),
      { hold: (operation) => (operation === 'GoalConfirmMutation' ? refusal.opened : null) },
    )
    const { view, section, button, press } = await openGoalsTab('g')
    const open = (title: string) => fireEvent.click(within(view.getByRole('list', { name: '목표 목록' })).getByText(title))
    await press()
    open('Goal h')
    await waitFor(() => expect(section().textContent).toContain('Rows of h counted'))
    expect(button()).toMatchObject({ disabled: true })
    await act(async () => refusal.open())
    await waitFor(() => expect(button()).toMatchObject({ disabled: false }))
    expect(within(section()).queryByRole('alert')).toBeNull()
    expect(shellToasts.value.map((toast) => toast.message).join('\n')).toContain('the Goal has another proof now')
    open('Goal g')
    await waitFor(() => expect(within(section()).getByRole('alert').textContent).toContain('the Goal has another proof now'))
  })

  it('finishes a confirmation that was recorded while the Goal stayed open', async () => {
    const confirmations = serve(
      [goal('g', 'AWAITING_CONFIRMATION', confirmed('g'))],
      () => ({ __typename: 'GoalConfirmed', goal: goal('g', 'COMPLETED', confirmed('g')) }),
    )
    const { view, press } = await openGoalsTab('g')
    await press()
    await waitFor(() => expect(view.queryByRole('region', { name: '목표 최종 완료 확인' })).toBeNull())
    expect(confirmations).toHaveLength(1)
  })

  it.each([
    ['Goals tab', () => openGoalsTab('g'), () => refreshGoalList('manual')],
    ['Inbox', () => openInbox(1), () => inboxGoalsRead.refresh('manual')],
  ] as const)('waits in the %s while the list of its Goal cannot be read again, beside the proof', async (_, open, reread) => {
    let away = false
    serve([goal('g', 'AWAITING_CONFIRMATION', proven('g'))], () => ({}), { areAway: () => away })
    const { view, button } = await open()
    await waitFor(() => expect(button()).toMatchObject({ disabled: false }))
    away = true
    await act(async () => { await reread() })
    expect(button()).toMatchObject({ disabled: true })
    expect(view.container.textContent).toContain('Rows of g counted')
    away = false
    await act(async () => { await reread() })
    expect(button()).toMatchObject({ disabled: false })
  })

  it('is not offered to an admin where the workspace is only shown, who still reads the proof', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    serve([goal('g', 'AWAITING_CONFIRMATION', proven('g'))], () => ({}))
    const tab = await openGoalsTab('g')
    expect(tab.section().textContent).toContain('Rows of g counted')
    expect(tab.button()).toBeNull()
    tab.view.unmount()

    const inbox = await openInbox(1)
    expect(inbox.detail().textContent).toContain('Rows of g counted')
    expect(inbox.view.getByTestId('inbox-answer-locked').textContent).toBe(READ_ONLY_DECISION_LOCKED)
    expect(within(inbox.detail()).queryByRole('button', { name: '최종 완료 확정' })).toBeNull()
  })

  it('takes the confirmed Goal off the Inbox with the answer', async () => {
    serve(
      [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'AWAITING_CONFIRMATION', proven('b'))],
      () => ({ __typename: 'GoalConfirmed', goal: goal('a', 'COMPLETED', confirmed('a')) }),
    )
    const inbox = await openInbox(2)
    fireEvent.click(inbox.row('Goal a')!)
    await act(async () => inbox.press())
    await waitFor(() => expect(inbox.row('Goal a')).toBeUndefined())
    expect(inbox.row('Goal b')).toBeDefined()
  })

  it('takes no press that was aimed at the Goal confirmed before it', async () => {
    const goals = [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'AWAITING_CONFIRMATION', proven('b'))]
    const confirmations = serve(goals, () => {
      goals[0] = goal('a', 'COMPLETED', confirmed('a'))
      return { __typename: 'GoalConfirmed', goal: goals[0] }
    })
    const inbox = await openInbox(2)
    fireEvent.click(inbox.row('Goal a')!)
    await act(async () => inbox.press())
    await waitFor(() => expect(inbox.detail().textContent).toContain('Rows of b counted'))

    inbox.press(SETTLED - 1)
    expect(shellToasts.value.at(-1)?.message).toContain('누른 것을 받지 않았습니다')
    expect(confirmations).toHaveLength(1)
    // A held Enter presses the button again and again.
    expect(fireEvent.keyDown(inbox.button(), { key: 'Enter', repeat: true })).toBe(false)

    await act(async () => inbox.press(1))
    await waitFor(() => expect(confirmations.at(-1)).toMatchObject({ input: { goalId: nodeId('b') } }))
  })

  it('keeps the confirmed Goal off the Inbox when a list read from before the confirmation ends', async () => {
    const goals = [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'AWAITING_CONFIRMATION', proven('b'))]
    const earlier = gate()
    let holding = false
    serve(goals, () => {
      goals[0] = goal('a', 'COMPLETED', confirmed('a'))
      return { __typename: 'GoalConfirmed', goal: goals[0] }
    }, { hold: (operation) => (holding && operation === 'InboxGoalsQuery' ? earlier.opened : null) })
    const inbox = await openInbox(2)
    fireEvent.click(inbox.row('Goal a')!)

    holding = true
    let read!: Promise<unknown>
    await act(async () => {
      inboxGoalsRead.invalidate()
      read = inboxGoalsRead.refresh('sse')
    })
    holding = false
    await act(async () => inbox.press())
    await waitFor(() => expect(inbox.row('Goal a')).toBeUndefined())
    await act(async () => {
      earlier.open()
      await read
    })
    expect(inbox.row('Goal a')).toBeUndefined()
    expect(inbox.row('Goal b')).toBeDefined()
  })

  it('lowers the count the Shell shows with the answer, without another request', async () => {
    serve(
      [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'AWAITING_CONFIRMATION', proven('b'))],
      () => ({ __typename: 'GoalConfirmed', goal: goal('a', 'COMPLETED', confirmed('a')) }),
    )
    const inbox = await openInbox(2)
    await act(async () => { await refreshPendingHitl(undefined, { sources: ['planning'] }) })
    expect(inboxPendingCount.value).toBe(2)
    fireEvent.click(inbox.row('Goal a')!)

    vi.mocked(fetch).mockClear()
    await act(async () => inbox.press())
    await waitFor(() => expect(inboxPendingCount.value).toBe(1))
    expect(vi.mocked(fetch).mock.calls.map(([input, init]) => parseGraphqlRequest(input, init)?.op)).toEqual(['GoalConfirmMutation'])
  })

  it('lets a second Goal be confirmed before the first answers, keeping each decision with its Goal', async () => {
    const first = gate()
    const second = gate()
    const replies = [first.opened, second.opened]
    const confirmations = serve(
      [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'AWAITING_CONFIRMATION', proven('b'))],
      () => ({ __typename: 'GoalConfirmationFailed', detail: replies.length === 2 ? 'a changed' : 'b changed' }),
      { hold: (operation) => (operation === 'GoalConfirmMutation' ? replies.shift() ?? null : null) },
    )
    const inbox = await openInbox(2)
    fireEvent.click(inbox.row('Goal a')!)
    await act(async () => inbox.press())
    fireEvent.click(inbox.row('Goal b')!)
    expect(inbox.button().disabled).toBe(false)
    await act(async () => inbox.press())
    expect(confirmations).toMatchObject([
      { input: { goalId: nodeId('a'), requestId: 'vr-a' } },
      { input: { goalId: nodeId('b'), requestId: 'vr-b' } },
    ])
    await act(async () => first.open())
    await waitFor(() => expect(shellToasts.value.some((toast) => toast.message.includes('a changed'))).toBe(true))
    expect(within(inbox.detail()).getByRole('button', { name: '확정 중…' })).toMatchObject({ disabled: true })
    expect(inbox.detail().textContent).toContain('Rows of b counted')
    expect(within(inbox.detail()).queryByRole('alert')).toBeNull()
    await act(async () => second.open())
    await waitFor(() => {
      expect(within(inbox.detail()).getByRole('alert').textContent).toContain('b changed')
      expect(inbox.button().disabled).toBe(false)
    })
  })

  it('checks the Goal again when the answer is lost and lets a still pending decision be retried', async () => {
    const lost = gate()
    const confirmations = serve(
      [goal('a', 'AWAITING_CONFIRMATION', proven('a'))],
      () => ({ __typename: 'GoalConfirmed', goal: goal('a', 'COMPLETED', confirmed('a')) }),
      { hold: (operation) => (operation === 'GoalConfirmMutation' ? lost.opened : null) },
    )
    const inbox = await openInbox(1)
    const before = inboxGoalsRead.answers.peek()
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      await act(async () => inbox.press())
      await act(async () => { await vi.advanceTimersByTimeAsync(DEFAULT_POST_TIMEOUT_MS - 1) })
      expect(within(inbox.detail()).getByRole('button', { name: '확정 중…' })).toMatchObject({ disabled: true })
      await act(async () => { await vi.advanceTimersByTimeAsync(1) })
    } finally {
      vi.useRealTimers()
      lost.open()
    }
    await waitFor(() => expect(inboxGoalsRead.answers.peek()).toBeGreaterThan(before))
    const alert = within(inbox.detail()).getByRole('alert').textContent
    expect(alert).toContain('결과를 확인하지 못했습니다')
    expect(alert).not.toContain('실패')
    expect(inbox.button().disabled).toBe(false)
    await act(async () => inbox.press())
    await waitFor(() => expect(inbox.row('Goal a')).toBeUndefined())
    expect(confirmations).toHaveLength(2)
  })

  it.each(['after', 'before'] as const)('opens the next request when the person comes back %s confirmation', async (when) => {
    const answer = gate()
    const goals = [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'AWAITING_CONFIRMATION', proven('b'))]
    serve(goals, () => {
      goals[0] = goal('a', 'COMPLETED', confirmed('a'))
      return { __typename: 'GoalConfirmed', goal: goals[0] }
    }, { hold: (operation) => (operation === 'GoalConfirmMutation' ? answer.opened : null) })
    const left = await openInbox(2)
    fireEvent.click(left.row('Goal a')!)
    left.press()
    left.view.unmount()
    if (when === 'after') await act(async () => answer.open())
    const back = await openInbox(when === 'after' ? 1 : 2)
    if (when === 'before') await act(async () => answer.open())
    await waitFor(() => expect(back.detail().textContent).toContain('Rows of b counted'))
    expect(back.over()).toBeNull()
  })

  it('is not called over while its answer is on the way, though a list read has it completed by then', async () => {
    const answer = gate()
    const goals = [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'AWAITING_CONFIRMATION', proven('b'))]
    serve(goals, () => {
      goals[0] = goal('a', 'COMPLETED', confirmed('a'))
      return { __typename: 'GoalConfirmed', goal: goals[0] }
    }, { hold: (operation) => (operation === 'GoalConfirmMutation' ? answer.opened : null) })
    const inbox = await openInbox(2)
    fireEvent.click(inbox.row('Goal a')!)
    await act(async () => inbox.press())
    await rereadInbox()
    expect(inbox.row('Goal a')).toBeUndefined()
    expect(inbox.detail().textContent).toContain('Rows of a counted')
    expect(inbox.over()).toBeNull()
    await act(async () => answer.open())
    await waitFor(() => expect(inbox.detail().textContent).toContain('Rows of b counted'))
  })

  it('shows that this Goal is being confirmed after a return, then allows a retry on refusal', async () => {
    const answer = gate()
    const goals = [goal('a', 'AWAITING_CONFIRMATION', proven('a'))]
    const confirmations = serve(goals, () => ({ __typename: 'GoalConfirmationFailed', detail: 'read it again' }), {
      hold: (operation) => operation === 'GoalConfirmMutation' ? answer.opened : null,
    })
    const left = await openInbox(1)
    await act(async () => left.press())
    left.view.unmount()
    const back = await openInbox(1)
    const pending = within(back.detail()).getByRole('button', { name: '확정 중…' })
    expect(pending).toMatchObject({ disabled: true })
    fireEvent.click(pending)
    expect(confirmations).toHaveLength(1)
    await act(async () => answer.open())
    await waitFor(() => expect(back.button().disabled).toBe(false))
    expect(back.detail().textContent).toContain('Rows of a counted')
    expect(back.over()).toBeNull()
  })

  it('cannot be given for a Goal that somebody else confirmed, whose proof stays until the person goes on', async () => {
    const goals = [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'AWAITING_CONFIRMATION', proven('b'))]
    serve(goals, () => ({}))
    const inbox = await openInbox(2)
    fireEvent.click(inbox.row('Goal a')!)
    goals[0] = goal('a', 'COMPLETED', confirmed('a'))
    await rereadInbox()
    expect(inbox.row('Goal a')).toBeUndefined()
    expect(inbox.over()).not.toBeNull()
    expect(inbox.detail().textContent).toContain('Rows of a counted')
    expect(within(inbox.detail()).queryByRole('button', { name: '최종 완료 확정' })).toBeNull()
    fireEvent.click(inbox.row('Goal b')!)
    expect(inbox.over()).toBeNull()
    expect(inbox.button().disabled).toBe(false)
  })
})

describe('the Goals the Inbox lists', () => {
  it('stand by when they were proven, each with its wait', async () => {
    serve([
      goal('later', 'AWAITING_CONFIRMATION', proven('later', '2026-12-08T03:30:00Z')),
      goal('earlier', 'AWAITING_CONFIRMATION', proven('earlier', '2026-12-08T01:30:00Z')),
    ], () => ({}))
    const { rows, row } = await openInbox(2)
    expect(rows()).toEqual([row('Goal earlier'), row('Goal later')])
    expect(rows().map((each) => within(each).queryByTestId('inbox-row-wait'))).not.toContain(null)
  })

  it('stay as they were read when an answer from before the proof ends later', async () => {
    serve([goal('a', 'AWAITING_CONFIRMATION', proven('a'))], () => ({}))
    const inbox = await openInbox(1)
    await act(async () => { await refreshPendingHitl(undefined, { sources: ['planning'] }) })
    goalsTabReads(goal('a', 'EXECUTING', proven('a')))
    expect(inbox.row('Goal a')).toBeDefined()
    expect(inboxPendingCount.value).toBe(1)
  })

  it('do not take a confirmed Goal back when an answer from before the confirmation ends later', async () => {
    serve(
      [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'AWAITING_CONFIRMATION', proven('b'))],
      () => ({ __typename: 'GoalConfirmed', goal: goal('a', 'COMPLETED', confirmed('a')) }),
    )
    const inbox = await openInbox(2)
    await act(async () => { await refreshPendingHitl(undefined, { sources: ['planning'] }) })
    fireEvent.click(inbox.row('Goal a')!)
    await act(async () => inbox.press())
    await waitFor(() => expect(inbox.row('Goal a')).toBeUndefined())
    goalsTabReads(goal('a', 'AWAITING_CONFIRMATION', proven('a')))
    expect(inbox.row('Goal a')).toBeUndefined()
    expect(inboxPendingCount.value).toBe(1)
  })

  it('are read again when the Inbox reopens after the Goal store could not be read', async () => {
    let readable = false
    serve([goal('a', 'AWAITING_CONFIRMATION', proven('a'))], () => ({}), { storeReadable: () => readable })
    const closed = await openInbox(0)
    await waitFor(() => expect(closed.view.container.textContent).toContain('goals.json'))
    closed.view.unmount()
    readable = true
    const reopened = await openInbox(1)
    expect(reopened.row('Goal a')).toBeDefined()
  })
})

describe('the Goals tab, while it is open', () => {
  it('reads its Goals again when a slower answer sets one back to waiting', async () => {
    const goals = [goal('a', 'AWAITING_CONFIRMATION', proven('a'))]
    const slow = gate()
    serve(goals, () => ({}), { hold: (operation) => (operation === 'InboxGoalsQuery' ? slow.opened : null) })
    const { view } = await openGoalsTab('a')
    const waiting = () => view.queryByRole('region', { name: '목표 최종 완료 확인' })
    const shellRead = inboxGoalsRead.refresh('mount')

    // Another browser confirms the Goal while the Shell's answer is on its way.
    goals[0] = goal('a', 'COMPLETED', confirmed('a'))
    await act(async () => {
      resourceCache.invalidateTopic('goals')
      await refreshGoalList('sse')
    })
    expect(waiting()).toBeNull()
    await act(async () => {
      slow.open()
      await shellRead
    })
    await waitFor(() => expect(waiting()).toBeNull())
  })
})

describe('the Goals tab, opened again', () => {
  it.each([
    ['the Shell was the first to read that a Goal was proven', goal('b', 'AWAITING_CONFIRMATION', proven('b')), () => inboxGoalsRead.refresh('manual')],
    ['the Lanes were the first to read that a Goal was paused', goal('b', 'PAUSED', idle), () => refreshWorkflowsGraphql('manual')],
  ])('shows its rows after %s', async (_, since, readElsewhere) => {
    const goals = [goal('a', 'AWAITING_CONFIRMATION', proven('a')), goal('b', 'EXECUTING', idle)]
    const later = gate()
    let holding = false
    serve(goals, () => ({}), {
      hold: (operation) => (holding && operation === 'GoalsTabGoalsQuery' ? later.opened : null),
    })
    const closed = await openGoalsTab('a')
    closed.view.unmount()

    goals[1] = since
    await act(async () => { await readElsewhere() })
    // The tab opens on what the store holds of its Goals.
    holding = true
    const { view } = await openGoalsTab('a')
    expect(within(view.getByRole('list', { name: '목표 목록' })).getByText('Goal b')).toBeTruthy()
    await act(async () => later.open())
  })
})
