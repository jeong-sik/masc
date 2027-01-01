import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import type { CollaborationBranch } from '../../api/keeper-turn-collaboration'
import { h } from '../../lib/html'
import { overlapOfDelegates, type RunContext } from '../../patchbay/run-context'
import { RunInputDetails } from '../../components/patchbay/patchbay-run-input'

const origin = { keeper: 'lead', ref: 'first#1' }
const next = { keeper: 'lead', ref: 'first#4' }

function branch(peer: string, ref: string, open: number, close: number): CollaborationBranch {
  return {
    peer, relation: 'DISPATCHED', state: 'SUCCEEDED', operationRef: peer[0]!.repeat(64),
    createdAt: open - 1, startedAt: null, settledAt: close,
    execution: { turnRef: ref, openedAt: open, closedAt: close },
    returns: [{ turnRef: 'first#3', openedAt: close + 1, closedAt: close + 2 }],
  }
}

const a = branch('alpha', 'same#8', 1, 6)
const b = branch('beta', 'same#8', 3, 7)
const view: RunContext = {
  ...origin,
  record: {
    blocks: [
      { block: 'keeper_instructions', bytes: 16, digest: 'c'.repeat(64) },
      { block: 'memory_os_recall', bytes: 48, digest: 'd'.repeat(64) },
    ],
    usage_scope: 'per_request', input_provenance: 'measured_request',
    input_tokens: 1024, output_tokens: 12, request_body_bytes: 512,
  },
  captured: {
    replyRequest: true, bodyBytes: 512, bodyHash: 'b'.repeat(64), partCount: 3,
    memory: { partIndex: 1, snapshotRevision: 21, facts: [{ memoryId: 'memory-one', factVersion: 'revision-42' }] },
    world: { partIndex: 2, facts: [{ factId: 'fact-one', revision: 3, updatedSeq: 90 }] },
  },
  collaboration: { partial: true, branches: [a, b] },
}

afterEach(cleanup)
describe('follow one finished turn through its captured request and other Keepers', () => {
  it('unions only measured intervals of distinct physical executions, including a three-way overlap', () => {
    const c = branch('charlie', 'extra#5', 4, 5)
    const later = branch('alpha', 'same#10', 7, 8)
    expect(overlapOfDelegates([b, later, a, c, { ...a, operationRef: 'e'.repeat(64) },
      { ...b, execution: null }, { ...b, relation: 'RECEIVED', peer: 'previous' },
      branch('skew', 'invalid#1', 7, 1)])).toEqual({ count: 4, peak: 3, overlapped: 3, total: 11, duration: 7 })
    expect(overlapOfDelegates([b, later])).toMatchObject({ peak: 1, overlapped: 0 })
  })

  it('explains why an unfinished or zero-length turn does not count toward concurrency', async () => {
    const running: CollaborationBranch = { ...b, state: 'RUNNING', execution: null, settledAt: null, returns: [] }
    const zero = branch('charlie', 'short#3', 5, 5)
    const read = vi.fn(async () => ({ ...view, collaboration: { partial: false, branches: [running, zero] } }))
    const ui = render(h(RunInputDetails, { read, origin }))
    fireEvent.click(ui.getByRole('button', { name: /협업 보기/ }))
    await ui.findByText(/대기·실행 중인 작업 1건 · 시작과 끝이 같은 턴 1건/)
    expect(ui.queryByText(/동시 실행 최대/)).toBeNull()
    ui.rerender(h(RunInputDetails, { read, origin, next }))
    expect(ui.getByRole('button', { name: '후속 턴 보기' })).toBeTruthy()
    expect(read).toHaveBeenCalledTimes(1)
  })

  it('opens on demand, distinguishes recorded sizes from transmitted memory, and visits each exact turn', async () => {
    const read = vi.fn(async (keeper: string, ref: string) =>
      ref === origin.ref ? view : { keeper, ref, record: view.record, captured: null, collaboration: null })
    const ui = render(h(RunInputDetails, { read, origin, next }))
    const button = (name: string | RegExp) => ui.getByRole('button', { name })
    expect(read).not.toHaveBeenCalled()
    fireEvent.click(button(/협업 보기/))
    const blocks = within(await ui.findByRole('table', { name: '입력 블록 구성' }))
    expect(blocks.getByRole('row', { name: /Memory 회상/ }).textContent).toContain('75.0%')
    expect(ui.getByText('개별 요청')).toBeTruthy()
    fireEvent.click(ui.getByText(/근거 ID와 버전 2건/))
    const memory = within(ui.getByRole('region', { name: '보관 입력의 기억' }))
    const sources = within(memory.getByRole('table', { name: '기억 출처와 버전' }))
    expect(sources.getByRole('row', { name: /일반 기억 · 보관 입력 2/ }).textContent).toContain('memory-one')
    expect(sources.getByRole('row', { name: /공유 기억 · 보관 입력 3/ }).textContent).toContain('fact-one')
    expect(read).toHaveBeenCalledTimes(1)
    expect(sources.getByText('revision-42')).toBeTruthy()
    expect(sources.getByText('r3 · 90')).toBeTruthy()
    expect(ui.getByText(/동시 실행 최대 2턴 · 겹친 시간 3초/)).toBeTruthy()
    expect(ui.getByText(/일부 경로가 빠질 수/)).toBeTruthy()
    fireEvent.click(button(/beta #8/))
    await ui.findByText(/요청 명세를 확인할 수 없습니다/)
    expect(read).toHaveBeenLastCalledWith('beta', 'same#8', expect.anything())
    expect(ui.queryByText('revision-42')).toBeNull()
    expect(ui.getByText('Memory 회상')).toBeTruthy()
    fireEvent.click(button('수신 턴으로'))
    const returns = await ui.findAllByRole('button', { name: /lead #3 수신/ })
    fireEvent.click(returns[0]!)
    await ui.findByText(/위임 기록을 확인할 수 없습니다/)
    expect(read).toHaveBeenLastCalledWith('lead', 'first#3', expect.anything())
    fireEvent.click(button('후속 턴 보기'))
    await ui.findByText('first#4')
    expect(read).toHaveBeenLastCalledWith('lead', next.ref, expect.anything())
  })

  it('cancels a stale read, refuses mismatched responses and never invents zero from unavailable data', async () => {
    let release!: (result: RunContext) => void
    const pending = new Promise<RunContext>(resolve => { release = resolve })
    const read = vi.fn((_keeper: string, _ref: string, _signal: AbortSignal) => pending)
      .mockResolvedValueOnce({ ...view, keeper: 'other' })
    const ui = render(h(RunInputDetails, { read, origin, next }))
    fireEvent.click(ui.getByRole('button', { name: /협업 보기/ }))
    await ui.findByRole('alert')
    fireEvent.click(ui.getByRole('button', { name: '근거 새로고침' }))
    const pendingSignal = read.mock.calls.at(-1)![2]
    read.mockResolvedValueOnce({ ...next, record: null, captured: null, collaboration: { partial: false, branches: [] } })
    fireEvent.click(ui.getByRole('button', { name: '후속 턴 보기' }))
    await ui.findByText(/조회 범위에서 확인된 위임과 수신 기록이 없습니다/)
    expect(pendingSignal.aborted).toBe(true)
    await act(async () => { release(view) })
    expect(ui.queryByText('Memory 회상')).toBeNull()
    expect(ui.getByText(/턴의 입력 구성을 확인할 수 없습니다/)).toBeTruthy()
    expect(ui.queryByText(/동시 실행 최대/)).toBeNull()
  })
})
