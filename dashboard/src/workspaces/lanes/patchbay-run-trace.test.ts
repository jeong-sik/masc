import { describe, expect, it, onTestFinished, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { err, ok } from '../../lib/result'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
import { withEarlier, type CablePassageLine } from '../../patchbay/cable-passages'
import type { PassageEvidence, TurnCalls } from '../../patchbay/passage-evidence'
import { html } from '../../lib/html'
import { TurnEvents } from '../../components/patchbay/patchbay-turn-events'
import { postForApproval, receiptLabel } from '../../components/patchbay/patchbay-delivery'
import { passageEvidence } from '../../patchbay/passage-evidence'
import { connectorTimelinePath, inboxItemPath } from '../../routes/paths'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { waitBreakdown } from '../../components/patchbay/patchbay-wait'
import { blankRackSnapshot, container, makeMockTransport, mountListening, mountRack, patchbayChanged, setUpRack } from './patchbay-rack.test-fixture'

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

  it('clips overlapping intervals to the wait, counts their union and refuses reversed clocks', () => {
    const item = (start: number, end: number) => ({ activity: 'SCHEDULED' as const, turn: { ...attempt, start, end } })
    const items = [item(18, 23), item(9, 12), item(11, 16), item(20, 25)]
    const result = waitBreakdown(10, 20, items)
    expect(result?.rows.map(({ from, to }) => [from, to])).toEqual([[10, 12], [11, 16], [18, 20]])
    expect(result?.occupied).toBe(8)
    expect(result?.other).toBe(2)
    expect(waitBreakdown(10, 9, items)).toBeNull()
    expect(waitBreakdown(10, 10, items)?.occupied).toBe(0)
    expect(waitBreakdown(10, 20, [], 5)).toMatchObject({ occupied: 10, ongoing: 10, other: 0, rows: [] })
    expect(waitBreakdown(10, 20, [item(9, 12)], 14)).toMatchObject({ occupied: 8, ongoing: 6, other: 2 })
    expect(waitBreakdown(10, 20, [item(9, 12)], 11)).toBeNull()
    expect(waitBreakdown(10, 20, [], 22)).toBeNull()
  })

  it.each([false, true])('clips both windows to a wait across the page boundary, retry=%s', retry => {
    const make = (ref: string, start: number, end: number) => ({ ...attempt, ref, start, end, until: end + 1 })
    const prior = make('prior', 1, 5)
    const last = make('last', 20, 22)
    const line = (first: boolean): CablePassageLine => ({
      at: 0, subjectKey: 'event', channelId: null, keeperName: keeper, inQueue: false, outcome: { kind: 'delivered' },
      event: { ref: event, verificationId: null, history: {
        keeper, running: null, before: first ? 'earlier' : null, boundary: first ? 'WINDOW_LIMIT' : 'LOG_START',
        waitCoverage: first ? 'EARLIER_NEEDED' : 'REACHED_DELIVERY',
        attempts: first ? [last] : retry ? [prior] : [],
        overlaps: first ? [{ activity: 'BOARD', turn: make('board', 11, 17) }]
          : [{ activity: 'TOOL_RESULT', turn: make('result', -2, 1) },
            { activity: 'SCHEDULED', turn: make('scheduled', 6, 10) }],
      } },
    })
    const latest = line(true)
    const page = { kind: 'lines' as const, currentCursor: 'same', newest: [latest], total: 1, waiting: null, unreadQueues: [] }
    const covered = { ...latest, event: { ...latest.event!, history: {
      ...latest.event!.history!, waitCoverage: 'REACHED_DELIVERY' as const,
    } } }
    const failed = { ...line(false), event: { ...line(false).event!, history: {
      ...line(false).event!.history!, boundary: 'READ_ERROR' as const, waitCoverage: 'NOT_MEASURED' as const,
    } } }
    const complete = { ...page, newest: [covered] }
    expect(withEarlier(complete, covered, { ...page, newest: [failed] })).toBe(complete)
    expect(withEarlier(complete, covered, { ...page, newest: [failed], currentCursor: 'changed' }).kind)
      .toBe('unreadable')
    const failedAtEdge = { ...failed, event: { ...failed.event!, history: {
      ...failed.event!.history!, attempts: [], overlaps: [],
    } } }
    const recoverable = withEarlier(page, latest, { ...page, newest: [failedAtEdge] })
    expect(recoverable).toBe(page)
    expect(latest.event?.history).toMatchObject({ before: 'earlier', waitCoverage: 'EARLIER_NEEDED' })
    const incomplete = withEarlier(page, latest, { ...page, newest: [failed] })
    expect(incomplete.kind === 'lines' && incomplete.newest[0]?.event?.history?.boundary).toBe('READ_ERROR')
    const joined = withEarlier(page, latest, { ...page, newest: [line(false)] })
    if (joined.kind !== 'lines') throw new Error('Anchored pages must join')
    const history = joined.newest[0]!.event!.history!
    expect(history.waitCoverage).toBe('REACHED_DELIVERY')
    const bad = { ...latest, event: { ...latest.event!, history: {
      ...latest.event!.history!, waitCoverage: 'CLOCK_CONFLICT' as const,
    } } }
    const joinedBad = withEarlier({ ...page, newest: [bad] }, bad, { ...page, newest: [line(false)] })
    expect(joinedBad.kind === 'lines' && joinedBad.newest[0]?.event?.history?.waitCoverage).toBe('CLOCK_CONFLICT')
    const span = waitBreakdown(history.attempts.at(-2)?.end ?? 0, last.start, history.overlaps!)
    expect([history.boundary, span?.occupied, span?.other]).toEqual(retry ? ['LOG_START', 10, 5] : ['LOG_START', 11, 9])
    expect(withEarlier(page, latest, { ...page, currentCursor: 'moved', newest: [line(false)] }).kind).toBe('unreadable')
  })

  it.each(['cable', 'keeper'])('holds the anchor on network errors and drops the pin on %s access loss', async scope => {
    const queued: CablePassageLine = { at, subjectKey: 'selected', keeperName: keeper, channelId: null, inQueue: true,
      outcome: { kind: 'delivered' }, event: { ref: event, verificationId: null,
        history: { keeper, running: null, attempts: [attempt], boundary: 'LOG_START' } } }
    const page = { kind: 'lines' as const, newest: [queued], total: 1, waiting: null, unreadQueues: [], currentCursor: 'pinned' }
    let release!: () => void
    const paused = new Promise<void>(resolve => { release = resolve })
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>()
      .mockResolvedValueOnce(ok(page))
      .mockResolvedValueOnce(err({ kind: 'network', status: 0, code: null, message: 'down', retryable: true }))
      .mockImplementationOnce(async () => { await paused; return ok(page) })
      .mockResolvedValueOnce(err({ kind: 'network', status: 0, code: null, message: 'interrupted', retryable: true }))
      .mockResolvedValueOnce(ok({ ...page, newest: [structuredClone(queued)] }))
      .mockResolvedValueOnce(scope === 'keeper'
        ? ok({ ...page, newest: [{ ...queued, event: { ...queued.event!, history: null } }] })
        : err({ kind: 'forbidden', status: 403, code: null, message: 'denied', retryable: false }))
    if (scope === 'keeper') read.mockResolvedValueOnce(ok({
      ...page, newest: [{ ...queued, inQueue: false, event: { ...queued.event!, history: null } }],
    }))
    read.mockResolvedValueOnce(ok(page))
    const base = snapshot()
    const calls = vi.fn<PassageEvidence['calls']>().mockResolvedValue({ entries: [], gap: false, reversed: false, truncated: false })
    const approvals = vi.fn<PassageEvidence['approvals']>().mockResolvedValue({ rows: [], partial: false, queueRead: true, windowMinutes: 10 })
    const { reconnect } = await mountListening(base, { current: base }, undefined,
      { cablePassages: read, passageEvidence: { calls, approvals, context: async () => null } })
    const rack = within(container)
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    await press(await rack.findByRole('button', { name: 'selected' }))
    const log = within(rack.getByTestId('pb-cable-passages'))
    await log.findByRole('alert')
    await press(log.getByTestId('pb-cable-passages-reread'))
    await reconnect()
    await act(async () => release())
    await waitFor(() => expect(read).toHaveBeenCalledTimes(4))
    expect(log.getByRole('alert').textContent).toContain('interrupted')
    const run = within(log.getByRole('region', { name: '실행 기록' }))
    expect(approvals).not.toHaveBeenCalled()
    expect(calls).not.toHaveBeenCalled()
    expect(run.queryByRole('list', { name: '승인과 도구의 시간순 기록' })).toBeNull()
    await act(async () => { fireEvent.change(run.getByRole('combobox'), { target: { value: attempt.ref } }) })
    await waitFor(() => expect(approvals.mock.calls.map(c => c[1])).toEqual([attempt.ref]))
    await reconnect()
    await waitFor(() => expect(log.queryByRole('alert')).toBeNull())
    expect(calls).toHaveBeenCalledTimes(1)
    await press(log.getByRole('button', { name: /격리 모의 보기/ }))
    await press(await log.findByRole('button', { name: '이 실행을 기준으로 고정' }))
    expect(log.getByRole('button', { name: '기준 해제' })).toBeTruthy()
    await reconnect()
    await waitFor(() => expect(log.queryByRole('button', { name: '기준 해제' })).toBeNull())
    if (scope === 'cable') expect(log.queryByRole('region', { name: '실행 기록' })).toBeNull()
    const before = approvals.mock.calls.length
    await reconnect()
    if (scope === 'keeper') {
      await waitFor(() => expect(log.getByTestId('pb-cable-passage').dataset.queued).toBe('false'))
      expect(read.mock.calls.at(-1)?.[6]).toBeUndefined()
      expect(read.mock.calls.at(-1)?.[7]?.pinnedKeeper).toBeUndefined()
      expect(log.queryByRole('list', { name: '승인과 도구의 시간순 기록' })).toBeNull()
      await reconnect()
    }
    expect(approvals).toHaveBeenCalledTimes(before)
    expect(calls).toHaveBeenCalledTimes(1)
    expect(read.mock.calls.slice(1).map(c => c[7]?.page?.cursor)).toEqual(Array(scope === 'keeper' ? 6 : 5).fill('pinned'))
    await press(log.getByTestId('pb-cable-passages-reread'))
    await log.findByRole('region', { name: '실행 기록' })
    expect(read.mock.calls.at(-1)?.[6]).toBe(event)
    expect(log.queryByRole('button', { name: '기준 해제' })).toBeNull()
  })

  it.each([true, false])('refreshes only queue membership and then checks a selected peer, mid-read=%s', async midRead => {
    const waiting: CablePassageLine = { at, subjectKey: 'broadcast', keeperName: keeper, channelId: null,
      outcome: { kind: 'delivered' }, inQueue: true, event: { ref: event, verificationId: null, history: null } }
    const peer: CablePassageLine = { ...waiting, keeperName: 'peer', inQueue: false }
    const page = { kind: 'lines' as const, total: 2, currentCursor: 'anchor', waiting: null, unreadQueues: [] }
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    let returnPeer!: () => void
    const checking = new Promise<void>(resolve => { returnPeer = resolve })
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>()
      .mockResolvedValueOnce(ok({ ...page, newest: [waiting, peer] }))
      .mockResolvedValueOnce(ok({ ...page, newest: [waiting, peer] }))
      .mockImplementationOnce(async () => {
        if (midRead) await held
        return ok({ ...page, newest: [{ ...waiting, inQueue: false }, peer] })
      })
    if (!midRead) read.mockResolvedValueOnce(err({
      kind: 'timeout', status: null, code: null, message: 'network stalled', retryable: true,
    }))
    read.mockImplementationOnce(async () => {
      await checking
      return ok({ ...page, newest: [waiting, { ...peer, event: { ...peer.event!, history: {
        keeper: 'peer', boundary: 'LOG_START', running: null, attempts: [attempt],
      } } }] })
    })
    const source = snapshot('group:builders.in.broadcast')
    const patch = source.patches[0]!
    const base = { ...source, patches: [{ ...patch, cables: [{ ...patch.cables[0]!,
      fromJack: 'domain:tasks.out.task_submitted', whenFilter: 'any' }] }] }
    const calls = vi.fn<PassageEvidence['calls']>().mockResolvedValue(null)
    const approvals = vi.fn<PassageEvidence['approvals']>().mockResolvedValue(null)
    const { send } = await mountListening(base, { current: base }, undefined,
      { cablePassages: read, passageEvidence: { calls, approvals } })
    const rack = within(container)
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    await press(await rack.findByRole('button', { name: 'broadcast', description: /imp/ }))
    const trace = within(await rack.findByRole('region', { name: '실행 기록' }))
    const notify = (topic: string, target = keeper) => send({ ...patchbayChanged(), data: {
      type: 'workspace_dataset_changed', dataset: 'dashboard_observation',
      topic, scope: topic === 'gate_queue' ? 'workspace' : ['keeper', target], ts_unix: at,
    } })
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    const drain = async () => { await act(async () => { await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS) }) }
    try {
      await notify('keeper_queue', 'peer')
      await notify('keeper_runtime_trace')
      await notify('keeper_turns')
      await notify('gate_queue')
      await drain()
      expect(read).toHaveBeenCalledTimes(2)
      // Without access to this Keeper, only the cable watch reports the
      // change. Cover a queued Keeper notice already in flight as well.
      const changed = midRead ? () => notify('keeper_queue') : () => send(patchbayChanged())
      await changed()
      await changed()
      await drain()
    } finally { vi.useRealTimers() }
    expect(read.mock.calls.map(args => args[6])).toEqual([undefined, event, undefined])
    expect(read.mock.calls[2]?.[7]?.page?.cursor).toBe('anchor')
    expect(calls).not.toHaveBeenCalled()
    expect(approvals).not.toHaveBeenCalled()
    expect(rack.getAllByTestId('pb-cable-passage')[0]?.dataset.queued).toBe(String(midRead))
    if (!midRead) await press(rack.getByRole('button', { name: '자동 갱신 켜짐' }))
    const picker = trace.getByRole('combobox')
    await act(async () => {
      picker.focus()
      fireEvent.change(picker, { target: { value: '1' } })
    })
    expect(document.activeElement).toBe(picker)
    expect(read.mock.calls.at(-1)?.[6]).toBe(event)
    expect(read.mock.calls.at(-1)?.[7]?.page?.cursor).toBe('anchor')
    expect(approvals).not.toHaveBeenCalled()
    if (midRead) expect(read.mock.calls[2]?.[5].aborted).toBe(true)
    else {
      const log = within(rack.getByTestId('pb-cable-passages'))
      await log.findByRole('alert')
      expect(picker).toHaveProperty('value', '1')
      expect(document.activeElement).toBe(picker)
      expect(trace.queryByRole('list', { name: '이 사건의 실행 순서' })).toBeNull()
      await press(log.getByTestId('pb-cable-passages-reread'))
      expect(log.queryByRole('alert')).toBeNull()
      expect(read.mock.calls.at(-1)?.[7]?.page?.cursor).toBe('anchor')
      expect(read.mock.calls.at(-1)?.[6]).toBe(event)
      expect(calls).not.toHaveBeenCalled()
    }
    await act(async () => returnPeer())
    await waitFor(() => expect(approvals.mock.calls.map(args => args.slice(0, 2))).toEqual([['peer', attempt.ref]]))
    await act(async () => release())
    expect(document.activeElement).toBe(picker)
    const auto = rack.getByRole('button', { name: midRead ? '자동 갱신 켜짐' : '최신 턴부터 다시 추적' })
    expect(auto.getAttribute('aria-pressed')).toBe(String(midRead))
    expect(auto).toHaveProperty('disabled', false)
    expect(calls.mock.calls.map(args => args[0])).toEqual(['peer'])
    expect(rack.getByRole('list', { name: '승인과 도구의 시간순 기록' })).toBeTruthy()

    // Returning to the list is not a successful refresh. A failed
    // recipient read stays visible even if a retry is still in flight.
    const log = within(rack.getByTestId('pb-cable-passages'))
    read.mockResolvedValueOnce(err({ kind: 'network', status: 0, code: null, message: 'interrupted', retryable: true }))
    await act(async () => { fireEvent.change(picker, { target: { value: '0' } }) })
    await log.findByRole('alert')
    let finish!: () => void
    if (midRead) {
      const later = new Promise<void>(resolve => { finish = resolve })
      read.mockImplementationOnce(async () => {
        await later
        return ok({ ...page, newest: [waiting] })
      })
      await press(log.getByTestId('pb-cable-passages-reread'))
    }
    await press(log.getByRole('button', { name: '전체 기록 보기' }))
    if (midRead) {
      expect(read.mock.calls.at(-1)?.[5].aborted).toBe(true)
      await act(async () => finish())
    }
    expect(log.getAllByTestId('pb-cable-passage')).toHaveLength(2)
    expect(log.getByRole('alert')).toBeTruthy()
    read.mockResolvedValueOnce(ok({ ...page, newest: [peer] }))
    await press(log.getByTestId('pb-cable-passages-reread'))
    expect(read.mock.calls.at(-1)?.[6]).toBeUndefined()
    expect(log.getAllByTestId('pb-cable-passage')).toHaveLength(1)
    expect(log.queryByRole('alert')).toBeNull()
    expect(approvals).toHaveBeenCalledTimes(1)
    expect(calls).toHaveBeenCalledTimes(1)
  })

  it('checks the pinned Keeper on the existing page read when selecting another recipient', async () => {
    const peer = 'second-keeper'
    const line = (name: string): CablePassageLine => ({
      at, subjectKey: name + '-run', keeperName: name, channelId: null, inQueue: false, outcome: { kind: 'delivered' },
      event: { ref: name, verificationId: null,
        history: { keeper: name, running: null, attempts: [attempt], boundary: 'LOG_START' } },
    })
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>().mockImplementation(
      async (_patch, _cable, _from, _to, _limit, _signal, selected, options) => ok({
        kind: 'lines', newest: [line(keeper), line(peer)], total: 2, unreadQueues: [], waiting: null,
        currentCursor: 'anchor', pinnedKeeperReadable: options?.pinnedKeeper === keeper && selected !== peer,
      }))
    const calls = vi.fn<PassageEvidence['calls']>().mockResolvedValue(null)
    const approvals = vi.fn<PassageEvidence['approvals']>().mockResolvedValue(null)
    await mountRack(snapshot(), { transport: { ...makeMockTransport([]), cablePassages: read,
      passageEvidence: { calls, approvals, context: async () => null } } })
    const rack = within(container)
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    const log = within(await rack.findByTestId('pb-cable-passages'))
    await press(await log.findByRole('button', { name: keeper + '-run' }))
    await press(await log.findByRole('button', { name: /격리 모의 보기/ }))
    await press(await log.findByRole('button', { name: '이 실행을 기준으로 고정' }))
    expect(read).toHaveBeenCalledTimes(2)
    await press(log.getByRole('button', { name: '전체 기록 보기' }))
    // Returning to the list only changes selection. The next actual
    // read must carry the pin, including a reload without a selection.
    expect(read).toHaveBeenCalledTimes(2)
    await press(log.getByTestId('pb-cable-passages-reread'))
    expect(read.mock.calls.at(-1)?.[7]?.pinnedKeeper).toBe(keeper)
    expect(await log.findByRole('button', { name: '기준 해제' })).toBeTruthy()
    await press(await log.findByRole('button', { name: peer + '-run' }))
    await log.findByRole('region', { name: '실행 기록' })
    expect(read.mock.calls.at(-1)?.[7]?.pinnedKeeper).toBe(keeper)
    expect(log.queryByRole('button', { name: '기준 해제' })).toBeNull()
    expect(read).toHaveBeenCalledTimes(4)
  })

  it('pages a filtered log and continues only the selected event across the turn window', async () => {
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>()
      .mockImplementation(async (_patch, _cable, _from, _to, _limit, _signal, selected, request) => {
        const pageTwo = request?.page?.cursor === 'second'
        const older = request?.earlier?.before === 'older'
        const line: CablePassageLine = {
          at, subjectKey: pageTwo ? 'older-row' : 'newest-row', keeperName: keeper, channelId: null, inQueue: false,
          outcome: { kind: 'delivered' }, event: { ref: pageTwo ? event : 'other', verificationId: null,
            history: !selected ? null : { keeper, running: null, attempts: older ? [attempt] : [],
              before: older ? null : 'older', boundary: older ? 'LOG_START' : 'WINDOW_LIMIT' } },
        }
        return ok({ kind: 'lines', total: 14, newest: [line], unreadQueues: [], waiting: null,
          currentCursor: pageTwo ? 'second' : 'first', nextCursor: pageTwo ? null : 'second' })
      })
    const calls = vi.fn<PassageEvidence['calls']>().mockResolvedValue(null)
    const approvals = vi.fn<PassageEvidence['approvals']>().mockResolvedValue(null)
    await mountRack(snapshot(), { transport: { ...makeMockTransport([]), cablePassages: read, passageEvidence: { calls, approvals } } })
    const rack = within(container)
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    const log = within(await rack.findByTestId('pb-cable-passages'))
    await act(async () => {
      fireEvent.change(log.getByRole('searchbox'), { target: { value: 'imp' } })
      fireEvent.change(log.getByLabelText('전달 결과'), { target: { value: 'DELIVERED' } })
      fireEvent.submit(log.getByRole('form'))
    })
    await press(await log.findByRole('button', { name: '다음 페이지' }))
    expect(read.mock.calls.at(-1)?.[7]?.page).toMatchObject({ cursor: 'second', search: 'imp', outcome: 'DELIVERED' })
    await press(await log.findByRole('button', { name: 'older-row' }))
    expect(read.mock.calls.at(-1)?.[6]).toBe(event)
    expect(calls).not.toHaveBeenCalled()
    await press(await log.findByRole('button', { name: '이전 턴 더 찾기' }))
    expect(read.mock.calls.at(-1)?.[7]?.earlier).toEqual({ before: 'older', keeperName: keeper })
    await waitFor(() => expect(calls.mock.calls.map(c => c[1].ref)).toEqual([attempt.ref]))
    expect(approvals.mock.calls[0]?.slice(0, 2)).toEqual([keeper, attempt.ref])
    await press(log.getByRole('button', { name: '전체 기록 보기' }))
    await press(log.getByRole('button', { name: '이전 페이지' }))
    expect(read.mock.calls.at(-1)?.[7]?.page).toMatchObject({ cursor: 'first', search: 'imp' })
    expect(read.mock.calls.at(-1)?.[6]).toBeUndefined()
  })

  it.each(['keeper_turns', 'gate_queue', 'keeper_runtime_trace', 'keeper_queue'])('follows a queued delivery on %s through close, then stops', async topic => {
    let phase: 'queued' | 'running' | 'closed' = 'queued'
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>().mockImplementation(async () => {
      const line: CablePassageLine = { at, subjectKey: 'queued', keeperName: keeper, channelId: null,
        outcome: { kind: 'delivered' }, inQueue: phase !== 'closed', event: { ref: event, verificationId: null,
          history: { keeper, attempts: phase === 'closed' ? [attempt] : [], boundary: 'LOG_START',
            running: phase === 'running' ? { ref: attempt.ref, start: attempt.start } : null,
            sample: phase === 'queued' ? { kind: 'waiting', observedAt: at + 0.5,
              other: { ref: 'other#99', source: 'DIRECT_REQUEST', start: at - 10, pendingTools: 3 } }
              : phase === 'running' ? { kind: 'receiving', observedAt: at + 3, pendingTools: 1 } : null,
          } } }
      return ok({ kind: 'lines', newest: [line], total: 1, waiting: null, unreadQueues: [], currentCursor: 'pin' })
    })
    const base = snapshot()
    const calls = vi.fn<PassageEvidence['calls']>().mockResolvedValue(null)
    const approvals = vi.fn<PassageEvidence['approvals']>().mockResolvedValue(null)
    const { send, reconnect } = await mountListening(base, { current: base }, undefined,
      { cablePassages: read, passageEvidence: { calls, approvals } })
    const rack = within(container)
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    await press(await rack.findByRole('button', { name: 'queued' }))
    const observed = await rack.findByRole('group', { name: '조회 시점의 Keeper' })
    const stage = () => rack.getByRole('region', { name: '마지막 확인' }).querySelector<HTMLElement>('[data-last-stage]')?.dataset.lastStage
    expect(stage()).toBe('queued')
    expect(observed.textContent).toMatch(/#99.*직접 요청/)
    expect(observed.textContent).toContain('3건')
    expect(approvals).not.toHaveBeenCalled()
    expect(calls).not.toHaveBeenCalled()
    const notice = { ...patchbayChanged(), data: { type: 'workspace_dataset_changed', dataset: 'dashboard_observation',
      topic: 'keeper_turns', ts_unix: at } }
    phase = 'running'
    const first = { ...notice, data: { ...notice.data, topic, scope: topic === 'gate_queue' ? 'workspace' : ['keeper', keeper] } }
    await send(first)
    await send(first)
    await waitFor(() => expect(approvals.mock.calls.map(c => c[1])).toEqual([attempt.ref]))
    expect(observed.isConnected).toBe(false)
    expect(stage()).toBe('started')
    const order = rack.getByRole('list', { name: '이 사건의 실행 순서' })
    expect(order.querySelector('[data-stage="request"]')?.textContent).toContain('결과 대기 1건')
    expect(calls).not.toHaveBeenCalled()
    phase = 'closed'
    await send(notice)
    await send(notice)
    await waitFor(() => expect(calls.mock.calls.map(c => c[1].ref)).toEqual([attempt.ref]))
    expect(approvals.mock.calls.map(c => c[1])).toEqual([attempt.ref, attempt.ref])
    expect(rack.getByRole('list', { name: '이 사건의 실행 순서' }).textContent).not.toContain('결과 대기 1건')
    expect(stage()).toBe('closed')
    expect(read.mock.calls.map(c => c[6])).toEqual([undefined, event, event, event])
    expect(read.mock.calls.at(-1)?.[7]?.page?.cursor).toBe('pin')
    await reconnect()
    expect(read).toHaveBeenCalledTimes(4)
  })

  it.each([false, true])('keeps the pending row reachable when a selected attempt expires=%s', async expires => {
    let retained = true
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>().mockImplementation(async () => {
      const line: CablePassageLine = { at, subjectKey: 'retry', keeperName: keeper, channelId: null,
        outcome: { kind: 'delivered' }, inQueue: true, event: { ref: event, verificationId: null,
          history: { keeper, running: null, attempts: retained ? [attempt] : [], boundary: 'LOG_START',
            sample: { kind: 'waiting', observedAt: at + 16, other: null } } } }
      return ok({ kind: 'lines', newest: [line], total: 1, waiting: null, unreadQueues: [], currentCursor: 'pin' })
    })
    const base = snapshot()
    const calls = vi.fn<PassageEvidence['calls']>().mockResolvedValue(null)
    const approvals = vi.fn<PassageEvidence['approvals']>().mockResolvedValue(null)
    const { send } = await mountListening(base, { current: base }, undefined,
      { cablePassages: read, passageEvidence: { calls, approvals } })
    const rack = within(container)
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    await press(await rack.findByRole('button', { name: 'retry' }))
    const trace = within(await rack.findByRole('region', { name: '실행 기록' }))
    const choice = trace.getByRole('combobox', { name: '처리 시도' })
    const elapsed = () => trace.getByRole('region', { name: '전달과 처리 시간' })
    expect(elapsed().textContent).toContain('이전 시도 종료 후 6초')
    expect(approvals).not.toHaveBeenCalled()
    expect(calls).not.toHaveBeenCalled()
    await act(async () => { fireEvent.change(choice, { target: { value: attempt.ref } }) })
    await waitFor(() => expect(approvals.mock.calls.map(c => c[1])).toEqual([attempt.ref]))
    expect(calls.mock.calls.map(c => c[1].ref)).toEqual([attempt.ref])
    expect(elapsed().querySelector('time')).toBeNull()
    if (expires) {
      retained = false
      await send({ ...patchbayChanged(), data: { type: 'workspace_dataset_changed', dataset: 'dashboard_observation',
        topic: 'keeper_turns', ts_unix: at } })
      await waitFor(() => expect(choice).toHaveProperty('value', ''))
      expect(trace.queryByRole('region', { name: '전달과 처리 시간' })).toBeNull()
    }
    const pending = within(choice).getByRole('option', { name: /대기열 상태/ }) as HTMLOptionElement
    await act(async () => { fireEvent.change(choice, { target: { value: pending.value } }) })
    expect(elapsed().textContent).toContain(expires ? '턴 시작 대기 16초' : '이전 시도 종료 후 6초')
    expect(elapsed().querySelector('time')?.dateTime).toBe(new Date((at + 16) * 1000).toISOString())
    expect(approvals).toHaveBeenCalledTimes(1)
  })

  it('never promotes approval, a neighbouring post, or an ambiguous receipt to a confirmed delivery', async () => {
    const approved = { kind: 'decided', id: 'primary', at, tool: 'keeper_surface_post', decision: 'approve',
      source: 'auto_judge', continuation: null, approvalRef: '4'.repeat(64) } as const
    const neighbour = { ...approved, id: 'other', approvalRef: '5'.repeat(64) }
    const turn = { ref: attempt.ref, start: attempt.start, closed: attempt }
    const post = (approvalRef: string, hasReceipt: boolean) => ({
      at: at + 3, tool: approved.tool, outcome: 'succeeded' as const,
      post: { kind: 'posted' as const, service: 'slack' as const, hasReceipt, approvalRef },
    })
    const evidence = (entries: TurnCalls['entries'], sameRef = false) => {
      const gate = { rows: [approved, sameRef ? { ...approved, id: 'duplicate' } : neighbour],
        partial: true, queueRead: false, windowMinutes: 10 }
      const calls = { entries, gap: true, truncated: false, reversed: false }
      return html`<${TurnEvents} gate=${gate} calls=${calls} turn=${turn} keeper=${keeper}
        read=${passageEvidence} selected=${null} onSelect=${vi.fn()} />`
    }
    const view = render(evidence([post(neighbour.approvalRef, true)]))
    const last = view.getByRole('region', { name: '마지막 확인' })
    const statuses = () => [...last.querySelectorAll<HTMLElement>('[data-last-stage]')].map(row => row.dataset.lastStage)
    expect(statuses()).toEqual(['approved', 'confirmed'])
    const trail = view.getByRole('region', { name: '승인별 실행과 발신' })
    const articles = within(trail).getAllByRole('article')
    await press(within(last).getAllByRole('button', { name: '근거 보기' })[1]!)
    expect(document.activeElement).toBe(articles[1])
    expect(articles[1]?.querySelector('[data-ack="confirmed"]')).not.toBeNull()
    view.rerender(evidence([post(approved.approvalRef, false)]))
    expect(statuses()).toEqual(['posted', 'approved'])
    expect(trail.querySelector('[data-ack]')).toBeNull()
    view.rerender(evidence([post(approved.approvalRef, true)], true))
    expect(statuses()).toEqual(['approved', 'approved'])
    expect(trail.querySelector('[data-ack]')).toBeNull()
  })

  it('keeps unreported post times out of the chronology and decision interval', async () => {
    const proof = '4'.repeat(64)
    const approval = { kind: 'decided', id: 'time', at, tool: 'keeper_surface_post', decision: 'approve',
      source: 'auto_judge', continuation: null, approvalRef: proof } as const
    const common = { keeper, record_kind: 'tool_call', outcome: 'succeeded' }
    const entries = [
      { ...common, tool: approval.tool, ts: null, duration_ms: null,
        post_observation: { service: 'slack', has_receipt: true }, post_approval_ref: proof },
      { ...common, tool: 'measured', ts: at + 3, duration_ms: 0 },
    ]
    vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(Response.json({
      keeper, health: 'ok', entries, count: entries.length,
      window: { scope: 'turn', from: attempt.start, until: attempt.until, truncated: false, clock_reversed: false },
    }))
    const calls = await passageEvidence.calls(keeper, attempt, new AbortController().signal)
    expect(calls?.entries.map(call => [call.at, call.durationMs])).toEqual([[null, undefined], [at + 3, 0]])
    const gate = { rows: [approval], partial: false, queueRead: true, windowMinutes: 10 }
    const turn = { ref: attempt.ref, start: attempt.start, closed: attempt }
    const view = render(html`<${TurnEvents} gate=${gate} calls=${calls} turn=${turn}
      keeper=${keeper} read=${passageEvidence} selected=${null} onSelect=${vi.fn()} />`)
    const events = within(view.getByRole('list', { name: '승인과 도구의 시간순 기록' })).getAllByRole('listitem')
    expect(events.at(-1)?.querySelector('time')).toBeNull()
    expect(events.at(-1)?.textContent).toContain('시각 미보고')
    expect(events.at(-1)?.textContent).toContain('미측정')
    expect(events.find(event => event.textContent?.includes('measured'))?.textContent).toContain('성공 · 0초')
    const trail = view.getByRole('region', { name: '승인별 실행과 발신' })
    expect(trail.textContent).toContain('판정 후 결과까지 시각 미보고')
    expect(trail.textContent).toContain('Slack 접수 확인')
  })

  it('keeps the connector receipt separately from the one approval that authorized this post', async () => {
    const proof = '2'.repeat(64)
    const row = { kind: 'decided', id: 'approval', at, tool: 'keeper_surface_post', decision: 'approve',
      source: 'auto_judge', continuation: null, approvalRef: proof } as const
    const entry = { keeper, record_kind: 'tool_call', tool: row.tool, ts: at + 1, outcome: 'succeeded',
      input: { text: 'private content' }, output: '{"status":"posted","message_id":"private-id"}',
      post_observation: { service: 'slack', has_receipt: true }, post_approval_ref: proof }
    const entries = [
      entry,
      { ...entry, post_approval_ref: undefined },
      { ...entry, outcome: 'failed', post_failure_effect: 'proven_post_effect' },
      { ...entry, post_observation: undefined },
      { ...entry, tool: 'other' },
    ]
    vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(Response.json({
      keeper, health: 'ok', entries, count: entries.length,
      window: { scope: 'turn', from: attempt.start, until: attempt.until, truncated: false, clock_reversed: false },
    }))
    const result = await passageEvidence.calls(keeper, attempt, new AbortController().signal)
    expect(result?.entries.map(call => call.post?.kind))
      .toEqual(['posted', 'posted', 'applied_with_failure', undefined, undefined])
    const calls = result!.entries
    expect(JSON.stringify(calls)).not.toMatch(/private/)
    expect(postForApproval(row, calls)).toBe(calls[0])
    expect(receiptLabel(calls[1]!)).toBe(receiptLabel(calls[0]!))
    expect(postForApproval({ ...row, approvalRef: undefined }, calls)).toBeNull()
    expect(postForApproval({ ...row, decision: 'reject' }, calls)).toBeNull()
    expect(postForApproval({ ...row, approvalRef: '1'.repeat(64) }, calls)).toBeNull()
    expect(postForApproval(row, [calls[0]!, calls[0]!])).toBeNull()
  })

  it('opens the held request, then distinguishes a prior refusal from the tools that actually ran', async () => {
    resetRelayEnvironmentForTest()
    onTestFinished(resetAuthStateForTests)
    authSession.value = makeSignedInSession({ role: 'admin' })
    const calls: string[] = []
    const history: unknown[] = []
    let retained = true
    const waits = { approvalId: 'review-1', keeperName: keeper, origin: { turnRef: 'trace-b#5' },
      toolName: 'outside_text_auto', heldTool: 'send_report', requestedAt: at + 14,
      phase: 'HUMAN_REQUIRED', waitsForPerson: true }
    const decision = { approvalId: 'review-0', keeperName: keeper, turnRef: attempt.ref, toolName: 'outside_text',
      continuationHistory: { boundary: 'LOG_START', runningSince: null, runningRef: null, attempts: [] },
      approvalRef: 'e'.repeat(64), recentSteps: [{ kind: 'REQUESTED', at: at + 6 }],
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
          __typename: 'PatchbayCablePassageLines', total: 1, waiting: null, unreadQueues: [], currentCursor: 'here', nextCursor: null,
          pinnedKeeperReadable: false,
          newest: [{ at, subjectKey: 'message', channelId: 'C1234', keeperName: keeper, outcome: 'DELIVERED',
            undelivered: null, refusalDetail: null, inQueue: true, eventRef: event, verificationId: null,
            turnHistory: selected === event ? { before: null, overlaps: [], waitCoverage: 'REACHED_DELIVERY',
              runningRef: waits.origin.turnRef, runningSince: at + 12, boundary: 'LOG_START',
              queueSample: { observedAt: at + 15, current: { turnRef: waits.origin.turnRef, startedAt: at + 12,
                wakeSource: 'QUEUED_INPUT', pendingTools: 1 } },
              attempts: retained ? [{ turnRef: attempt.ref, openedAt: attempt.start, closedAt: attempt.end,
                callsUntil: attempt.until, outcome: attempt.outcome }] : [] } : null }],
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
    const rows = () => trace.getByRole('list', { name: '승인과 도구의 시간순 기록' })
    expect(rows().textContent).toContain('send_report')
    expect(rows().textContent).not.toContain('post_draft')
    await act(async () => { fireEvent.change(trace.getByRole('combobox'), { target: { value: attempt.ref } }) })
    await waitFor(() => expect(rows().textContent).toContain('read_thread'))
    expect(calls).toEqual([attempt.ref])
    expect(gateReads.at(-1)).toEqual({ keeperName: keeper, turnRef: attempt.ref })
    expect(rows().textContent).toContain('post_draft')
    expect(trace.queryByRole('link')).toBeNull()
    expect(rows().textContent).not.toMatch(/hidden_|send_report|private-/)
    await press(log.getByTestId('pb-cable-passages-reread'))
    await waitFor(() => expect(calls).toEqual([attempt.ref, attempt.ref]))
    expect(gateReads.at(-1)).toEqual({ keeperName: keeper, turnRef: attempt.ref })
    retained = false
    await press(log.getByTestId('pb-cable-passages-reread'))
    const expired = within(await log.findByRole('region', { name: '실행 기록' }))
    expect(expired.getByRole('combobox')).toHaveProperty('value', '')
    expect(gateReads).toHaveLength(3)
    expect(calls).toHaveLength(2)
    expect(expired.queryByRole('link')).toBeNull()
    await press(log.getByRole('button', { name: '전체 기록 보기' }))
    expect(log.queryByRole('region', { name: '실행 기록' })).toBeNull()
  })

  it('inspects one decision-driven continuation at a time, even when a turn took two decisions', async () => {
    const first = { ...attempt, ref: 'trace-a#7', start: at + 19, end: at + 21, until: at + 22 }
    const last = { ...attempt, ref: 'trace-b#7', start: at + 28, end: at + 31, until: at + 32 }
    const line: CablePassageLine = {
      at, subjectKey: 'input', channelId: null, keeperName: keeper, outcome: { kind: 'delivered' }, inQueue: false,
      event: { ref: event, verificationId: null, history: { keeper, running: null, boundary: 'LOG_START', attempts: [attempt] } },
    }
    const read: PatchbayTransport['cablePassages'] = async () => ok({
      kind: 'lines', newest: [line], total: 1, unreadQueues: [], waiting: null,
    })
    const calls = vi.fn<PassageEvidence['calls']>().mockImplementation(async (_, selected) => ({
      entries: [{ at: selected.start + 1, tool: selected.ref === last.ref ? 'last-only' : 'read', outcome: 'succeeded' as const }],
      gap: false, reversed: false, truncated: false,
    }))
    let retained = [first, last]
    const approvals = vi.fn<PassageEvidence['approvals']>().mockImplementation(async () => ({
      queueRead: true, partial: false, windowMinutes: 60,
      rows: [retained, [last]].map((attempts, i) => ({
        id: 'decision-' + i, tool: 'review', at: at + 17 + i, kind: 'decided', decision: 'approve', source: 'auto_judge',
        continuation: { keeper, running: null, boundary: 'LOG_START', attempts },
      } as const)),
    }))
    await mountRack(snapshot(), { transport: { ...makeMockTransport([]), cablePassages: read, passageEvidence: { calls, approvals } } })
    const rack = within(container)
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    await press(await rack.findByRole('button', { name: 'input' }))
    const trace = within(await rack.findByRole('region', { name: '실행 기록' }))
    const picker = await trace.findByRole('combobox')
    expect(calls.mock.calls.map(args => args[1].ref)).toEqual([attempt.ref])
    const pick = (value: string) => act(async () => { fireEvent.change(picker, { target: { value } }) })
    const stages = () => [...container.querySelectorAll<HTMLElement>('[data-last-stage]')].map(row => row.dataset.lastStage)
    expect(stages()).toEqual(['approved', 'approved'])
    await pick(last.ref)
    expect(stages()).toEqual(['received', 'received'])
    expect(trace.getByRole('link').getAttribute('href')).toBe('#' + connectorTimelinePath({
      kind: 'turn', keeper, turnRef: last.ref, from: last.start, until: last.until,
    }))
    expect(await trace.findByText('last-only')).toBeTruthy()
    await pick(first.ref)
    expect(stages()).toEqual(['received', 'approved'])
    expect(calls.mock.calls.map(args => args[1].ref)).toEqual([attempt.ref, last.ref, first.ref])
    expect(calls.mock.calls[1]![2].aborted).toBe(true)
    expect(trace.queryByText('last-only')).toBeNull()
    expect(approvals).toHaveBeenCalledTimes(1)
    const refresh = async () => {
      await press(rack.getByTestId('pb-cable-passages-reread'))
      return within(await rack.findByRole('region', { name: '실행 기록' }))
    }
    const again = await refresh()
    expect(await again.findByRole('combobox')).toHaveProperty('value', first.ref)
    retained = [last]
    const missing = await refresh()
    expect(await missing.findByRole('status')).toBeTruthy()
    expect(missing.getByRole('combobox')).toHaveProperty('value', '')
    expect(missing.queryByRole('link')).toBeNull()
    expect(calls.mock.calls.filter(args => args[1].ref === last.ref)).toHaveLength(1)
  })

  it('reads one recipient, retires that read on a change, and never synthesizes results on a failed or withheld read', async () => {
    const delivery = (name: string, readable: boolean): CablePassageLine => ({
      at, subjectKey: 'same-input', channelId: null, keeperName: name, outcome: { kind: 'delivered' }, inQueue: false,
      event: { ref: event, verificationId: null, history: readable
        ? { keeper: name, running: null, boundary: 'LOG_START', attempts: [attempt] } : null },
    })
    const bob = delivery('bob', true)
    const pending = { ...bob, inQueue: true, event: { ...bob.event!,
      history: { ...bob.event!.history!, attempts: [], running: { ref: 'pending#4', start: at + 1 } } } }
    let newest: CablePassageLine[] = [pending, delivery('alice', true), delivery('chris', false)]
    const read: PatchbayTransport['cablePassages'] = async () => ok({
      kind: 'lines', newest, total: newest.length, unreadQueues: [], waiting: null, currentCursor: 'pinned',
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
    await press(await rack.findByRole('button', { name: 'same-input', description: /alice/ }))
    const trace = within(await rack.findByRole('region', { name: '실행 기록' }))
    const pick = async (value: number) => {
      await act(async () => { fireEvent.change(trace.getByRole('combobox'), { target: { value: String(value) } }) })
    }
    expect(calls.mock.calls.map(args => args[0])).toEqual(['alice'])
    // The selected recipient has already finished. A peer can finish
    // while it isn't being followed, without any further notifications.
    newest = [bob, ...newest.slice(1)]
    await pick(0)
    expect(approvals.mock.calls.map(args => args[1])).toEqual([attempt.ref, attempt.ref])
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
    newest = [delivery('bob', true)]
    await press(rack.getByTestId('pb-cable-passages-reread'))
    const stale = within(await rack.findByRole('region', { name: '실행 기록' }))
    expect(stale.getByRole('combobox')).toHaveProperty('value', '-1')
    expect(calls.mock.calls.map(args => args[0])).toEqual(['alice', 'bob'])
    expect(approvals.mock.calls.map(args => args[0])).toEqual(['alice', 'bob'])
  })

  it('keeps page navigation controls available when page 2+ returns an empty passage slice', async () => {
    const pageOneLine: CablePassageLine = {
      at, subjectKey: 'newest-row', keeperName: keeper, channelId: null, inQueue: false,
      outcome: { kind: 'delivered' }, event: { ref: event, verificationId: null, history: null },
    }
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>()
      .mockImplementation(async (_patch, _cable, _from, _to, _limit, _signal, _selected, request) => {
        if (request?.page?.cursor === 'second') {
          return ok({
            kind: 'lines', total: 1, newest: [], unreadQueues: [], waiting: null,
            currentCursor: 'second', nextCursor: null,
          })
        }
        return ok({
          kind: 'lines', total: 1, newest: [pageOneLine], unreadQueues: [], waiting: null,
          currentCursor: 'first', nextCursor: 'second',
        })
      })
    const calls = vi.fn<PassageEvidence['calls']>().mockResolvedValue(null)
    const approvals = vi.fn<PassageEvidence['approvals']>().mockResolvedValue(null)
    await mountRack(snapshot(), {
      transport: { ...makeMockTransport([]), cablePassages: read, passageEvidence: { calls, approvals } },
    })
    const rack = within(container)
    await press(rack.getByRole('button', { name: '기록으로 따라가기' }))
    const log = within(await rack.findByTestId('pb-cable-passages'))
    expect(await log.findByRole('button', { name: 'newest-row' })).toBeTruthy()

    // Navigate to page 2 which returns newest: [] -> pagination controls stay usable instead of stranding the user.
    await press(log.getByRole('button', { name: '다음 페이지' }))
    await waitFor(() => {
      expect(log.getByRole('status').textContent).toContain('이 페이지에 표시할 통과 기록이 없습니다.')
    })
    const prevBtn = log.getByRole('button', { name: '이전 페이지' }) as HTMLButtonElement
    const newestBtn = log.getByRole('button', { name: '최신 기록부터' }) as HTMLButtonElement
    expect(prevBtn.disabled).toBe(false)
    expect(newestBtn.disabled).toBe(false)

    // Return to page 1 via 이전 페이지.
    await press(prevBtn)
    expect(await log.findByRole('button', { name: 'newest-row' })).toBeTruthy()

    // Return to newest page from an empty page 2 via 최신 기록부터.
    await press(log.getByRole('button', { name: '다음 페이지' }))
    await waitFor(() => expect(log.queryByRole('button', { name: 'newest-row' })).toBeNull())
    await press(log.getByRole('button', { name: '최신 기록부터' }))
    expect(await log.findByRole('button', { name: 'newest-row' })).toBeTruthy()
  })
})
