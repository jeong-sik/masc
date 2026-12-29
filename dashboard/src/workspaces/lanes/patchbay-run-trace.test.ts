import { describe, expect, it, onTestFinished, vi } from 'vitest'
import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { ok } from '../../lib/result'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
import type { CablePassageLine } from '../../patchbay/cable-passages'
import type { PassageEvidence, TurnCalls } from '../../patchbay/passage-evidence'
import { inboxItemPath } from '../../routes/paths'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { blankRackSnapshot, container, makeMockTransport, mountRack, setUpRack } from './patchbay-rack.test-fixture'

const at = 1_800_000_000
const keeper = 'imp'
const event = 'e'.repeat(64)
const cable = {
  id: 'called', fromJack: 'keeper:imp.out.owner_mention', toJack: 'keeper:imp.in.inbox',
  wake: 'NOW', whenFilter: 'channel:C1234', gate: null, excludeActor: false,
} as const
const attempt = { ref: 'trace-a#5', start: at + 1, end: at + 10, until: at + 11, outcome: 'ERRORED' } as const

function snapshot(toJack: string = cable.toJack) {
  const base = blankRackSnapshot()
  return { ...base, patches: [{ ...base.patches[0]!, cables: [{ ...cable, toJack }] }] }
}

const press = async (element: HTMLElement) => { await act(async () => { fireEvent.click(element) }) }

describe('following a saved Keeper input to its own turn', () => {
  setUpRack()

  it('opens the held request, then distinguishes a prior refusal from the tools that actually ran', async () => {
    resetRelayEnvironmentForTest()
    onTestFinished(resetAuthStateForTests)
    authSession.value = makeSignedInSession({ role: 'admin' })
    const calls: string[] = []
    const history: unknown[] = []
    const waits = { approvalId: 'review-1', keeperName: keeper, origin: { turnRef: 'trace-b#5' },
      toolName: 'outside_text_auto', heldTool: 'send_report', requestedAt: at + 14,
      phase: 'HUMAN_REQUIRED', waitsForPerson: true }
    const decision = { approvalId: 'review-0', keeperName: keeper, turnRef: attempt.ref, toolName: 'outside_text',
      heldTool: 'post_draft', resolvedAt: at + 7, decisionKind: 'REJECT', decisionSource: 'HUMAN_OPERATOR' }
    const gateReads: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const query = parseGraphqlRequest(input, init)
      const json = (data: unknown) => Response.json({ data })
      if (query?.op === 'GateSlackAppChannelsReadQuery') return json({ gateSlackAppChannels: [{ mappingId: 'C1234', name: 'team' }] })
      if (query?.op === 'PatchbayCablePassagesQuery') {
        const selected = query.vars.historyForEvent
        history.push(selected)
        return json({ patchbayCablePassages: {
          __typename: 'PatchbayCablePassageLines', total: 1, waiting: null, unreadQueues: [],
          newest: [{ at, subjectKey: 'message', channelId: 'C1234', keeperName: keeper, outcome: 'DELIVERED',
            undelivered: null, refusalDetail: null, inQueue: true, eventRef: event, verificationId: null,
            turnHistory: selected === event ? { runningRef: waits.origin.turnRef, runningSince: at + 12, boundary: 'LOG_START',
              attempts: [{ turnRef: attempt.ref, openedAt: attempt.start, closedAt: attempt.end,
                callsUntil: attempt.until, outcome: attempt.outcome }] } : null }],
        } })
      }
      if (query?.op === 'PatchbayTurnApprovalsQuery') {
        gateReads.push(query.vars.turn)
        return json({ dashboardGate: {
          approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: [waits,
            { ...waits, approvalId: decision.approvalId, origin: { turnRef: attempt.ref } }] },
          recentResolved: { __typename: 'DashboardGateRecentResolvedReady',
            page: { windowMinutes: 120, truncated: false, scanExhausted: false },
            items: [decision,
              { ...decision, approvalId: 'foreign', keeperName: 'other', heldTool: 'hidden_other' },
              { ...decision, approvalId: 'older', turnRef: 'trace-c#5', heldTool: 'hidden_trace' },
              { ...decision, approvalId: 'unbound', turnRef: null, heldTool: 'hidden_unknown' }] },
        } })
      }
      const url = new URL(String(input), 'http://dashboard.test')
      if (url.pathname.endsWith('/keepers/imp/tool-calls')) {
        calls.push(url.searchParams.get('turn_ref') ?? '')
        return Response.json({ keeper, health: 'ok', count: 1,
          window: { scope: 'turn', from: attempt.start, until: attempt.until, truncated: false, clock_reversed: false },
          entries: [{ keeper, record_kind: 'tool_call', tool: 'read_thread', outcome: 'succeeded', ts: at + 4,
            input: 'private-input', output: 'private-output' }] })
      }
      return new Response('{}', { status: 503 })
    })
    await mountRack(snapshot(), { transport: {
      ...makeMockTransport([]), cablePassages: defaultPatchbayTransport.cablePassages,
      passageEvidence: defaultPatchbayTransport.passageEvidence,
    } })
    const rack = within(container)
    await waitFor(() => expect(rack.getByRole('list', { name: '설정된 실행 순서' }).textContent).toContain('#team'))
    expect(history).toEqual([])
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    const log = within(await rack.findByTestId('pb-cable-passages'))
    expect(gateReads).toEqual([])
    await press(log.getByRole('button', { name: '#team' }))
    const trace = within(await log.findByRole('region', { name: '실행 기록' }))
    expect((await trace.findByRole('link')).getAttribute('href')).toBe('#' + inboxItemPath('channel_gate', waits.approvalId))
    expect(history).toEqual([null, event])
    expect(gateReads).toEqual([{ keeperName: keeper, turnRef: waits.origin.turnRef }])
    expect(calls).toEqual([])
    const rows = () => trace.getByRole('list', { name: '이 턴의 승인과 도구 기록' })
    expect(rows().textContent).toContain('send_report')
    expect(rows().textContent).not.toContain('post_draft')
    await act(async () => { fireEvent.change(trace.getByRole('combobox'), { target: { value: attempt.ref } }) })
    await waitFor(() => expect(rows().textContent).toContain('read_thread'))
    expect(calls).toEqual([attempt.ref])
    expect(gateReads.at(-1)).toEqual({ keeperName: keeper, turnRef: attempt.ref })
    expect(rows().textContent).toContain('post_draft')
    expect(trace.queryByRole('link')).toBeNull()
    expect(rows().textContent).not.toMatch(/hidden_|send_report|private-/)
    await press(log.getByRole('button', { name: '전체 기록 보기' }))
    expect(log.queryByRole('region', { name: '실행 기록' })).toBeNull()
  })

  it('reads one recipient, retires that read on a change, and never synthesizes results on a failed or withheld read', async () => {
    const delivery = (name: string, readable: boolean): CablePassageLine => ({
      at, subjectKey: 'same-input', channelId: null, keeperName: name, outcome: { kind: 'delivered' }, inQueue: false,
      event: { ref: event, verificationId: null, history: readable
        ? { keeper: name, running: null, boundary: 'LOG_START', attempts: [attempt] } : null },
    })
    const newest = [delivery('alice', true), delivery('bob', true), delivery('chris', false)]
    const read: PatchbayTransport['cablePassages'] = async () => ok({
      kind: 'lines', newest, total: newest.length, unreadQueues: [], waiting: null,
    })
    let resolveLate!: (value: TurnCalls | null) => void
    const late = new Promise<TurnCalls | null>(resolve => { resolveLate = resolve })
    const calls = vi.fn<PassageEvidence['calls']>((name) => name === 'alice' ? late : Promise.resolve(null))
    const approvals = vi.fn<PassageEvidence['approvals']>().mockResolvedValue(null)
    const base = snapshot('group:builders.in.broadcast')
    const patch = base.patches[0]!
    await mountRack({ ...base, patches: [{ ...patch, cables: [{ ...patch.cables[0]!,
      fromJack: 'domain:tasks.out.task_submitted', whenFilter: 'any' }] }] }, {
      transport: { ...makeMockTransport([]), cablePassages: read, passageEvidence: { calls, approvals } },
    })
    const rack = within(container)
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    await press((await rack.findAllByRole('button', { name: 'same-input' }))[0]!)
    const trace = within(await rack.findByRole('region', { name: '실행 기록' }))
    const pick = async (value: number) => {
      await act(async () => { fireEvent.change(trace.getByRole('combobox'), { target: { value: String(value) } }) })
    }
    expect(calls.mock.calls.map(args => args[0])).toEqual(['alice'])
    await pick(1)
    expect(calls.mock.calls[0]![2].aborted).toBe(true)
    await act(async () => {
      resolveLate({ truncated: false, gap: false, reversed: false, entries: [{ at, tool: 'alice-only', outcome: 'succeeded' }] })
    })
    expect(trace.getAllByRole('alert').length).toBeGreaterThan(0)
    expect(trace.queryByText('alice-only')).toBeNull()
    await pick(2)
    expect(calls.mock.calls.map(args => args[0])).toEqual(['alice', 'bob'])
    expect(approvals.mock.calls.map(args => args[0])).toEqual(['alice', 'bob'])
    expect(trace.queryByRole('alert')).toBeNull()
  })
})
