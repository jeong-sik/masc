import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { useState } from 'react'
import { h } from '../../lib/html'
import type { PassageAttempt, PassageTurnHistory, WaitOverlap } from '../../patchbay/cable-passages'
import { comparableUsage, matchingBlocks, matchingMemory, sameBody, sameRun, summarizeRun,
  type RecordedRun, type RunSample } from '../../patchbay/run-comparison'
import { replayQueue, replayWorkers } from '../../patchbay/run-replay'
import type { RunContext } from '../../patchbay/run-context'
import type { CollaborationBranch } from '../../api/keeper-turn-collaboration'
import { RunInputDetails } from '../../components/patchbay/patchbay-run-input'
import { WaitBreakdown } from '../../components/patchbay/patchbay-wait'

const attempt = (ref: string, start: number, end: number): PassageAttempt =>
  ({ ref, start, end, until: end + 1, outcome: 'COMPLETED' })
const job = (ref: string, from: number, to: number, activity: WaitOverlap['activity'] = 'SCHEDULED'): WaitOverlap =>
  ({ turn: attempt(ref, from, to), activity })
const turn = attempt('one#7', 122, 130)
const history: PassageTurnHistory = {
  keeper: 'lead', running: null, boundary: 'LOG_START', attempts: [turn],
  overlaps: [job('one#5', 97, 103, 'TOOL_RESULT'), job('one#6', 104, 121)],
}
const source: RecordedRun = {
  keeper: 'lead', turn, delivered: 100, history, mention: true, event: 'a'.repeat(64),
  calls: { entries: [{ tool: 'lookup', at: 125, outcome: 'succeeded' }], truncated: false, gap: false, reversed: false },
  gate: { rows: [], partial: false, queueRead: true, windowMinutes: 10 },
}
const context: RunContext = {
  keeper: 'lead', ref: turn.ref,
  record: { blocks: [{ block: 'dynamic_context', bytes: 128, digest: 'b'.repeat(64) }],
    input_provenance: 'measured_request', usage_scope: 'per_request', request_body_bytes: 1024,
    selected_model: 'worker', input_tokens: 1000 },
  captured: { partCount: 1, bodyBytes: 1024, bodyHash: 'a'.repeat(64), replyRequest: true,
    memory: { partIndex: 0, snapshotRevision: 3, facts: [{ memoryId: 'one', factVersion: '1' }] }, world: null },
  collaboration: { partial: false, branches: [] },
}

afterEach(cleanup)
describe('isolated policy comparisons on recorded work', () => {
  it('leaves active work and unobserved gaps intact and conserves the finish time', () => {
    const order = structuredClone(history)
    const plan = replayQueue(100, turn, order)
    expect(plan).toMatchObject({ kind: 'modeled', observed: 22, alternate: 5, elapsed: 8,
      locked: 3, other: 2, moved: [history.overlaps![1]!.turn], lastFinish: 130 })
    expect(order).toEqual(history)
    const trial = (overlaps: WaitOverlap[]) => replayQueue(100, turn, { ...history, overlaps })
    expect(trial([job('1', 100, 109), job('2', 110, 121, 'MIXED')])).toMatchObject({ alternate: 22, moved: [] })
    expect(trial([job('1', 96, 109), job('2', 110, 121)])).toMatchObject({ alternate: 11, lastFinish: 130 })
    expect(trial([job('3', 119, 121), job('1', 101, 113), job('2', 114, 118, 'APPROVAL')]))
      .toMatchObject({ alternate: 20, moved: [{ ref: '3' }] })
    expect(trial([job('1', 101, 118), job('2', 116, 120)])).toMatchObject({ reason: 'ambiguous' })
    expect(trial([job('1', 105, 123)])).toMatchObject({ reason: 'ambiguous' })
    expect(trial([job('1', 106, 110), job('1', 111, 122)])).toMatchObject({ reason: 'ambiguous' })
    expect(trial([job('1', 100, 112)])).toMatchObject({ alternate: 22, moved: [] })
    expect(trial([job('1', 101, 102), job('2', 109, 113)])).toMatchObject({ alternate: 17, lastFinish: 130 })
    expect(trial([job('1', 110, 107)])).toMatchObject({ reason: 'clock' })
    const windowed = { ...history, boundary: 'WINDOW_LIMIT', before: 'older' } as const
    expect(replayQueue(100, turn, windowed)).toEqual(plan)
    expect(replayQueue(100, turn, { ...windowed, overlaps: history.overlaps!.slice(1) }))
      .toMatchObject({ reason: 'missing' })
    expect(replayQueue(100, turn, { ...windowed, boundary: 'READ_ERROR' }))
      .toMatchObject({ reason: 'missing' })
    expect(replayQueue(100, turn, { ...history, attempts: [attempt('first', 100, 102), turn] }))
      .toMatchObject({ reason: 'retry' })
  })

  it('uses a covered idle gap without reading an unrelated older page and refuses contradictory clocks', () => {
    const idle = { ...history, waitCoverage: 'REACHED_DELIVERY', boundary: 'WINDOW_LIMIT',
      before: 'older', overlaps: history.overlaps!.slice(1) } as const
    expect(replayQueue(100, turn, idle)).toMatchObject({ observed: 22, alternate: 5 })
    expect(summarizeRun({ ...source, history: idle }, null))
      .toMatchObject({ wait: 22, occupied: 17, attempt: 1, waitPartial: false })
    const reversed = { ...history, waitCoverage: 'CLOCK_CONFLICT' } as const
    expect(replayQueue(100, turn, reversed)).toEqual({ kind: 'unavailable', reason: 'clock' })
    expect(summarizeRun({ ...source, history: reversed }, null))
      .toMatchObject({ wait: null, occupied: null, attempt: null })
    for (const waitCoverage of ['EARLIER_NEEDED', 'NOT_MEASURED'] as const) {
      expect(replayQueue(100, turn, { ...idle, waitCoverage })).toMatchObject({ reason: 'missing' })
    }
  })

  it('keeps a batch together and serializes jobs assigned to the same Keeper', () => {
    const work = (peer: string, turnRef: string, openedAt: number, closedAt: number): CollaborationBranch =>
      ({ peer, relation: 'DISPATCHED', state: 'SUCCEEDED', operationRef: turnRef, execution: { turnRef, openedAt, closedAt },
        startedAt: null, createdAt: null, settledAt: closedAt, returns: [] })
    const a = work('alpha', 'a#1', 0, 3)
    const b = work('beta', 'b#1', 0, 6)
    const branches = [a, b, { ...a, operationRef: 'batched' }, work('alpha', 'a#2', 5, 10)]
    expect(replayWorkers({ partial: false, branches })).toEqual({ count: 3, keepers: 2, serial: 14, parallel: 8, recorded: 10 })
    expect(replayWorkers({ partial: true, branches })).toBeNull()
    expect(replayWorkers({ partial: false, branches: [a, { ...b, state: 'RUNNING' }] })).toBeNull()
    expect(replayWorkers({ partial: false, branches: [...branches, work('alpha', 'a#1', 0, 4)] })).toBeNull()
  })

  it('checks identity, input digests and usage scope before comparing observations', () => {
    const base = summarizeRun(source, context)
    expect(sameRun(base, { ...base, keeper: 'other' })).toBe(false)
    expect(sameRun(base, { ...base, ref: 'another#7' })).toBe(false)
    expect(sameBody(base, { ...base, event: 'different' })).toBe(true)
    expect(sameBody(base, { ...base, body: { ...base.body!, hash: 'c'.repeat(64) } })).toBe(false)
    expect(sameBody(base, summarizeRun(source, { ...context, ref: 'another#7' }))).toBeNull()
    expect(comparableUsage(base, base)).toBe(true)
    for (const change of [{ scope: 'turn_total' }, { provenance: 'context_estimate' }, { model: 'local' }] as const) {
      expect(comparableUsage(base, { ...base, usage: { ...base.usage!, ...change } })).toBe(false)
    }
    const total = summarizeRun(source, { ...context, record: {
      ...context.record!, usage_scope: 'turn_total', input_provenance: undefined,
    } })
    expect(comparableUsage(total, total)).toBe(true)
    expect(comparableUsage(total, base)).toBe(false)
    const withTotal = (change: Partial<NonNullable<RunSample['usage']>>) =>
      ({ ...total, usage: { ...total.usage!, ...change } })
    expect(comparableUsage(total, withTotal({ provenance: 'measured_request' }))).toBe(true)
    for (const change of [{ input: undefined }, { model: 'other' }, { provenance: 'agent_held_context' },
      { provenance: 'context_estimate' }, { scope: 'conversation_cumulative' }] as const) {
      expect(comparableUsage(total, withTotal(change))).toBe(false)
    }
    const original = base.usage!.blocks
    const missingBlocks = summarizeRun(source, { ...context, record: { ...context.record!, blocks: [] } })
    expect(missingBlocks.usage?.bytes).toBeNull()
    expect(matchingBlocks(original, missingBlocks.usage?.blocks)).toBeNull()
    expect(matchingBlocks(original, [...original, ...original])).toEqual({ names: ['dynamic_context'], bytes: 128 })
    expect(matchingBlocks(original, [{ ...original[0]!, digest: 'other' }])?.bytes).toBe(0)
    expect(matchingMemory(base.memory, [['one', '2'], ['two', '1']])).toEqual({ same: 0, changed: 1, added: 1, absent: 0 })
    expect(matchingMemory(null, base.memory)).toBeNull()
    const windowed = { ...history, boundary: 'WINDOW_LIMIT', before: 'older' } as const
    expect(summarizeRun({ ...source, history: windowed }, null))
      .toMatchObject({ attempt: 1, wait: 22, waitPartial: false, occupied: 20 })
    const missing = summarizeRun({ ...source, calls: null, gate: null,
      history: { ...windowed, overlaps: history.overlaps!.slice(1) } }, null)
    expect(missing).toMatchObject({ tools: null, gate: null, attempt: null, wait: 22, waitPartial: true, occupied: null })
  })

  it('opens only the selected overlapping turn, shows uncertain calls, and cancels a superseded read', async () => {
    const waitRecord = vi.fn(async (_keeper: string, _turn: string, _signal: AbortSignal) =>
      ({ kind: 'direct' as const, requestMs: undefined }))
    const calls = vi.fn(async (keeper: string, row: PassageAttempt, _signal: AbortSignal) => {
      if (keeper !== 'lead') throw new Error('unrelated keeper')
      return { entries: [{ tool: row.ref === 'one#5' ? 'lookup' : 'report', at: row.end,
        outcome: 'unsettled' as const, durationMs: 2750 }], truncated: false, gap: true, reversed: false }
    })
    const context = vi.fn(async () => null)
    const read = { calls, context, waitRecord, approvals: vi.fn(async () => null) }
    const ui = render(h(WaitBreakdown, { received: 100, turn: { ref: turn.ref, start: turn.start, closed: turn }, history, read }))
    expect(calls).not.toHaveBeenCalled()
    fireEvent.click(ui.getByRole('button', { name: /#5/ }))
    const prior = within(await ui.findByRole('region', { name: '겹친 턴의 근거' }))
    await prior.findByText('lookup')
    expect(prior.getByText(/일부 호출/)).toBeTruthy()
    expect(prior.getByText(/가장 긴 호출/).textContent).toContain('2.75초')
    expect(prior.getByText(/가장 긴 호출/).textContent).toContain('결과 미확정')
    fireEvent.click(ui.getByRole('button', { name: /#6/ }))
    await ui.findByText('report')
    expect(ui.queryByText('lookup')).toBeNull()
    expect(calls.mock.calls[0]![2].aborted).toBe(true)
    expect(waitRecord.mock.calls.map(call => call[1])).toEqual(['one#5', 'one#6'])
    expect(calls.mock.calls.map(call => call[1].ref)).toEqual(['one#5', 'one#6'])
    expect(context).not.toHaveBeenCalled()
    expect(read.approvals).not.toHaveBeenCalled()
  })

  it('pins one observation, compares a second and drops the baseline, without a replay request', async () => {
    const read = vi.fn(async (keeper: string, ref: string) => ({
      ...context, keeper, ref, record: { ...context.record!, input_tokens: ref === turn.ref ? 1000 : 950,
        blocks: ref === turn.ref ? context.record!.blocks : [] },
      collaboration: { partial: false, branches: [] },
    }))
    function Example({ run }: { run: RecordedRun }) {
      const [pinned, pin] = useState<RunSample | null>(null)
      return h(RunInputDetails, { key: run.turn.ref, read, origin: { keeper: run.keeper, ref: run.turn.ref },
        comparison: { board: { pinned, pin }, run } })
    }
    const ui = render(h(Example, { run: source }))
    const button = (name: string | RegExp) => ui.getByRole('button', { name })
    fireEvent.click(button(/협업 보기/))
    await ui.findByRole('table', { name: '입력 블록 구성' })
    fireEvent.click(button(/격리 모의 보기/))
    expect(ui.getByText('5초')).toBeTruthy()
    fireEvent.click(button('이 실행을 기준으로 고정'))
    expect(read).toHaveBeenCalledTimes(1)
    const second = attempt('one#8', 210, 224)
    const run = { ...source, turn: second, delivered: 200, event: 'other',
      history: { ...history, overlaps: [], attempts: [second] } }
    ui.rerender(h(Example, { run }))
    fireEvent.click(button(/격리 모의 보기/))
    const table = within(await ui.findByRole('table', { name: '기준과 선택한 실행' }))
    expect(table.getByRole('row', { name: /입력 토큰/ }).textContent).toContain('−50')
    expect(table.getByRole('row', { name: /시작 대기/ }).textContent).toContain('−12초')
    const cells = (pattern: RegExp) => within(table.getByRole('row', { name: pattern }))
      .getAllByRole('cell').map(cell => cell.textContent)
    expect(cells(/입력 블록 합계/)).toEqual(['128 B', '미확인', '—'])
    expect(cells(/최대 동시 턴/)).toEqual(['0', '0', '—'])
    expect(ui.getByText('서로 다른 사건')).toBeTruthy()
    expect(ui.getByText('직렬화된 모델 요청 본문 일치')).toBeTruthy()
    ui.rerender(h(Example, { run: { ...run, history: { ...run.history, waitCoverage: 'CLOCK_CONFLICT' } } }))
    const conflict = within(ui.getByRole('table', { name: '기준과 선택한 실행' }))
    expect(conflict.getByRole('row', { name: /시작 대기/ }).textContent).toContain('시각 순서 불일치')
    expect(ui.queryByText(/조회 범위가 전달 시점/)).toBeNull()
    await act(async () => { fireEvent.click(button('비교 닫기')) })
    expect(ui.queryByRole('table', { name: '기준과 선택한 실행' })).toBeNull()
    expect(read).toHaveBeenCalledTimes(2)
  })
})
