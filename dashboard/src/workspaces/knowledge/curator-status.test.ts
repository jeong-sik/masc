// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { rereadMountedViews } from '../../core/observer'
import { html } from '../../lib/html'
import { CuratorStatus } from './curator-status'

function ended(classification: Record<string, unknown>) {
  return {
    owner: {
      pending: false, in_flight: false, observation_retry: false, set_aside: 0,
      activity: { kind: 'waiting' },
      last_pass: {
        started_at: '2026-12-28T00:00:00Z', ended_at: '2026-12-28T00:01:00Z',
        outcome: { kind: 'ended', classification },
      },
    },
  }
}

let answer: unknown
const latest = { committed_at: '2026-12-28T00:00:12.000Z', confirmed: 3 }
const history = { since: '2026-12-27T22:15:00.000Z', confirmed: 29, batches: 5, latest }

beforeEach(() => {
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => Response.json(answer)))
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

it('drops the previous diagnostic when the new read only permits the current phase', async () => {
  const detail = 'fixture-keeper: rejected job'
  const { owner } = ended({ kind: 'host_failed', detail })
  answer = { owner: { ...owner, assignment_history: history } }
  const view = render(html`<${CuratorStatus} />`)
  await waitFor(() => expect(view.container.textContent).toContain(detail))
  expect(view.getByText('누적 분류')).toBeTruthy()
  let release!: (response: Response) => void
  const pending = new Promise<Response>(resolve => { release = resolve })
  vi.mocked(fetch).mockReturnValueOnce(pending)
  act(() => { rereadMountedViews() })
  expect(view.container.querySelector('[aria-busy="true"]')).not.toBeNull()
  expect(view.container.textContent).not.toContain(detail)
  expect(view.container.querySelector('time, data')).toBeNull()
  release(Response.json({ owner: { phase: 'asking' } }))
  const phase = await view.findByRole('status')
  expect(phase.textContent).toBeTruthy()
  expect(view.container.textContent).not.toContain(detail)
  expect(view.container.querySelector('time')).toBeNull()
  expect(view.container.querySelector('.kn-notice--warn')).toBeNull()
})

it.each([
  { label: 'missing history', fields: {} },
  { label: 'invalid history', fields: { assignment_history: { ...history, batches: 0 } } },
])('shows only the off status with $label', async ({ fields }) => {
  const { owner } = ended({ kind: 'not_asked', reason: 'off', detail: 'the lane is off' })
  answer = { owner: { ...owner, ...fields } }
  const view = render(html`<${CuratorStatus} />`)
  await waitFor(() => expect(view.container.querySelector('[aria-busy="false"]')).not.toBeNull())
  expect(view.container.querySelector('.kn-notice--warn')).toBeNull()
  expect(view.getByText('공유 기억 분류가 꺼져 있습니다.')).toBeTruthy()
  expect(view.container.querySelector('dl')).toBeNull()
  expect(view.container.textContent).not.toContain('the lane is off')
})

it.each([
  { label: 'empty counts', outcomes: [], showsError: false },
  { label: 'an outcome', outcomes: [{ kind: 'fact_excluded', confirmed: 1 }], showsError: true },
  { label: 'malformed counts', outcomes: 'unknown', showsError: true },
])('validates $label when the confirmed total is zero', async ({ outcomes, showsError }) => {
  const { owner } = ended({ kind: 'drained' })
  const started = { since: history.since, confirmed: 0, batches: 0, latest: null, outcomes }
  answer = { owner: { ...owner, assignment_history: started } }
  const view = render(html`<${CuratorStatus} />`)
  await view.findByText('누적 분류')
  expect(view.queryByText('분류별 건수를 확인할 수 없습니다.') !== null).toBe(showsError)
  expect(view.queryByText('누적 내역') !== null).toBe(showsError)
})

it('keeps confirmed assignments with their own read across withdrawal, retry and failure', async () => {
  const { owner } = ended({ kind: 'withdrawn', reason: 'input_committed' })
  const first = { subjects: 7, confirmed: 3 }
  const retry = { subjects: 5, confirmed: 0 }
  const asking = {
    ...owner, assignment_history: history, current_progress: retry, activity: { kind: 'recording_answer', facts: 2 },
    last_pass: { ...owner.last_pass, progress: first },
  }
  answer = { owner: asking }
  const view = render(html`<${CuratorStatus} />`)
  const counts = (title: string) => Array.from(
    view.getByText(title).nextElementSibling!.querySelectorAll('data'), node => Number(node.value),
  )
  await view.findByText('이번 정리')
  expect(counts('이번 정리')).toEqual([retry.subjects, retry.confirmed])
  expect(counts('직전 정리')).toEqual([first.subjects, first.confirmed])
  const times = () => Array.from(
    view.getByText('누적 분류').nextElementSibling!.querySelectorAll('time'), node => node.dateTime,
  )
  expect(times()).toEqual([history.since, latest.committed_at])
  const update = async (next: unknown) => {
    answer = { owner: next }
    act(() => { rereadMountedViews() })
    expect(view.container.querySelector('data')).toBeNull()
    await view.findByText('직전 정리')
  }
  await update({ ...asking, current_progress: { subjects: 1, confirmed: 2 } })
  expect(view.queryByText('이번 정리')).toBeNull()
  expect(counts('직전 정리')).toEqual([first.subjects, first.confirmed])
  const failed = ended({ kind: 'host_failed', detail: 'recording' }).owner
  await update({ ...failed, assignment_history: history, current_progress: first,
    last_pass: { ...failed.last_pass, progress: retry } })
  expect(view.queryByText('이번 정리')).toBeNull()
  expect(counts('직전 정리')).toEqual([retry.subjects, 0])
  expect(counts('누적 분류')).toEqual([history.confirmed, history.batches, latest.confirmed])
  expect(times()).toEqual([history.since, latest.committed_at])
  const started = { since: '2026-12-28T02:00:00.000Z', confirmed: 0, batches: 0, latest: null }
  await update({ ...owner, last_pass: null, assignment_history: started })
  expect(counts('누적 분류')).toEqual([0, 0])
  expect(times()).toEqual([started.since])
  await update({ ...owner, last_pass: { ...owner.last_pass, progress: null } })
  expect(counts('직전 정리')).toEqual([])
  expect(view.queryByText('누적 분류')).toBeNull()
})

it('keeps assignment outcomes separate from claim counts, totals and the reader on refresh', async () => {
  const { owner } = ended({ kind: 'drained' })
  const single = { kind: 'claim_joined', stage: 'observed', confirmed: 12 }
  const outcomes = [
    { kind: 'claim_created', stage: 'observed', confirmed: 10 },
    { kind: 'claim_created', stage: 'consolidated', confirmed: 1 },
    single,
    { ...single, stage: 'consolidated', confirmed: 1 },
    { ...single, stage: 'crystallized', confirmed: 1 },
    { kind: 'conflict_created', confirmed: 1 },
    { kind: 'conflict_joined', confirmed: 1 },
    { kind: 'fact_excluded', confirmed: 2 },
  ]
  const report = (rows: unknown, gains?: unknown) => ({
    owner: { ...owner, assignment_history: { ...history, outcomes: rows, join_support_gains: gains } },
  })
  answer = report(outcomes, 0)
  const view = render(html`<${CuratorStatus} />`)
  const list = () => view.queryByRole('list', { name: '확정 당시 분류 내역' })
  const values = (node: Element) => Array.from(node.querySelectorAll('data'), n => Number(n.value))
  const refresh = () => act(() => { rereadMountedViews() })
  const reveal = await view.findByRole('button', { name: /주장 분류/, expanded: false })
  expect(values(reveal)).toEqual([25, 3])
  const change = () => view.queryByRole('group', { name: '주장별 지지 변화' })
  expect(values(change()!)).toEqual([14, 0])
  expect(list()).toBeNull()
  fireEvent.click(reveal)
  const rows = await view.findByRole('list', { name: '확정 당시 분류 내역' })
  expect(reveal.getAttribute('aria-controls')).toBe(rows.parentElement!.id)
  expect(values(rows)).toEqual([10, 1, 12, 1, 1, 1, 1, 2])
  expect(values(view.getByText('주장에 합류 · 한 Keeper').closest('li')!)).toEqual([12])
  expect(values(view.getByText('주장에 합류 · 여러 Keeper').closest('li')!)).toEqual([1])
  answer = report(outcomes, 2)
  refresh()
  await waitFor(() => expect(values(change()!)).toEqual([14, 2]))
  // Only two joins in these batches could have added another Keeper.
  answer = report(outcomes, 3)
  refresh()
  await view.findByText('지지 Keeper 추가 건수를 확인할 수 없습니다.')
  expect(change()).toBeNull()
  expect(values(list()!)).toEqual([10, 1, 12, 1, 1, 1, 1, 2])
  for (const broken of [
    [single],
    [single, { ...single, confirmed: history.confirmed - single.confirmed }],
    [{ ...single, stage: 'unknown', confirmed: history.confirmed }],
    [{ kind: 'fact_excluded', stage: 'observed', confirmed: history.confirmed }],
    [{ ...single, confirmed: history.confirmed, keeper: 'private' }],
    [{ ...single, confirmed: history.confirmed }, { kind: 'conflict_joined', confirmed: 0 }],
  ]) {
    answer = report(broken)
    refresh()
    await view.findByText('분류별 건수를 확인할 수 없습니다.')
    expect(view.queryByRole('button', { name: /주장 분류/ })).toBeNull()
    expect(list()).toBeNull()
    expect(values(view.getByText('누적 분류').nextElementSibling!)).toEqual([29, 5, 3])
    expect(view.container.textContent).not.toContain('private')
  }
  answer = report([{ kind: 'fact_excluded', confirmed: history.confirmed }])
  refresh()
  const exclusions = await view.findByRole('button', { name: /충돌·제외/, expanded: true })
  expect(values(exclusions)).toEqual([history.confirmed])
  expect(values(list()!)).toEqual([history.confirmed])
  fireEvent.click(exclusions)
  expect(list()).toBeNull()
  answer = report(outcomes)
  refresh()
  fireEvent.click(await view.findByRole('button', { name: /주장 분류/, expanded: false }))
  await waitFor(() => expect(list()).not.toBeNull())
  expect(change()).toBeNull()
  answer = { owner: { ...owner, phase: 'reading', assignment_history: { ...history, outcomes, join_support_gains: 2 } } }
  refresh()
  await view.findByRole('status')
  expect(list()).toBeNull()
  expect(values(view.container)).toEqual([])
})

it('keeps wait outcomes, calls and overlapping withdrawal checks separate across owner reads', async () => {
  const { owner } = ended({ kind: 'drained' })
  const search = { dispatched: 5, granted: 2, stopped: 1, wait_ms: 4035.2 }
  const classify = { dispatched: 6, granted: 0, stopped: 1, wait_ms: 0.6 }
  const work = {
    since: history.since, search, classify, search_reuses: 1,
    withdrawals: { input_committed: 2, lane_changed: 1 },
    input_checks: { neighbor: 2, continuity: 1 },
    continuity_checks: { read_unverified: 1, notice_without_proof: 1 },
  }
  const report = (work_history: unknown) => ({ owner: { ...owner, assignment_history: history, work_history } })
  const numbers = (node: Element) => Array.from(node.querySelectorAll('data'), d => Number(d.value))
  const refresh = async (next: unknown) => {
    answer = next
    act(() => { rereadMountedViews() })
    expect(view.container.querySelector('table, data, time')).toBeNull()
    await waitFor(() => expect(view.container.querySelector('[aria-busy="false"]')).not.toBeNull())
  }
  answer = report(work)
  const view = render(html`<${CuratorStatus} />`)
  const table = await view.findByRole('table')
  expect(Array.from(table.querySelectorAll('tbody tr'), numbers))
    .toEqual([[5, 4035.2, 2, 1], [6, 0.6, 0, 1]])
  const button = view.getByRole('button', { expanded: false })
  expect(numbers(button)).toEqual([3])
  fireEvent.click(button)
  expect(numbers(view.getByRole('list', { name: '철회 사유' }))).toEqual([2, 1])
  expect(numbers(view.getByRole('list', { name: '입력 확인 실패' }))).toEqual([2, 1])
  expect(numbers(view.getByRole('list', { name: '저장 이력 확인 실패' }))).toEqual([1, 1])
  const rejectionList = () => view.queryByRole('list', { name: '검색 응답 거절 사유' })
  const summary = () => numbers(view.getByRole('group', { name: '검색어 재사용·응답 거절·요청 철회' }))
  expect(rejectionList()).toBeNull()
  expect(summary()).toEqual([1, 3])
  await refresh(report({ ...work, search_rejections: {} }))
  expect(summary()).toEqual([1, 0, 3])
  expect(rejectionList()).toBeNull()
  // Validation can run before the walk completes and publishes its dispatch count.
  await refresh(report({ ...work, search_rejections: { alternative_words: 5, wrong_count: 1 } }))
  expect(summary()).toEqual([1, 6, 3])
  expect(numbers(rejectionList()!)).toEqual([5, 1])
  for (const invalid of [null, [], { wrong_count: 0 }, { wrong_shape: -1 }, { result_limit: 0.5 },
    { wrong_shape: Number.MAX_SAFE_INTEGER, wrong_count: 1 }]) {
    await refresh(report({ ...work, search_rejections: invalid }))
    expect(summary()).toEqual([1, 3])
    expect(rejectionList()).toBeNull()
    expect(numbers(view.getByRole('list', { name: '철회 사유' }))).toEqual([2, 1])
  }
  await refresh(report({ ...work, search: { ...search, dispatched: 8 }, search_reuses: 2 }))
  expect(numbers(view.getByRole('table'))[0]).toBe(8)
  expect(summary()).toEqual([2, 3])
  expect(view.getByRole('button', { expanded: true })).toBeTruthy()
  await refresh(report({
    ...work,
    search: { ...search, wait_ms: 60_000 },
    classify: { ...classify, wait_ms: 119_000, id: 'private-keeper' },
    withdrawals: { ...work.withdrawals, 'private-keeper': 4 },
    search_rejections: { result_limit: 2, 'untrusted-id': 3 },
    input_checks: { ...work.input_checks, 'new-check': 1 },
    future: 'private-keeper',
  }))
  const waits = Array.from(view.getByRole('table').querySelectorAll('tbody tr'), row =>
    row.querySelectorAll('td')[1]!.querySelector('data')!)
  expect(waits.map(d => Number(d.value))).toEqual([60_000, 119_000])
  expect(waits[0]!.textContent).not.toEqual(waits[1]!.textContent)
  expect(summary()).toEqual([1, 5, 7])
  expect(numbers(rejectionList()!)).toEqual([2])
  expect(view.container.textContent).not.toContain('untrusted-id')
  expect(numbers(view.getByRole('list', { name: '철회 사유' }))).toEqual([2, 1])
  expect(view.container.textContent).not.toContain('private-keeper')
  expect(view.container.textContent).not.toContain('new-check')
  for (const fields of [
    { search_reuses: 3 }, { withdrawals: { input_committed: -1 } }, { withdrawals: { 'new-reason': 0.5 } },
    { input_checks: { neighbor: 1 } }, { continuity_checks: { read_unverified: 2 } },
  ]) {
    await refresh(report({ ...work, ...fields }))
    expect(numbers(view.getByRole('table'))).toEqual([5, 4035.2, 2, 1, 6, 0.6, 0, 1])
    expect(view.queryByRole('group', { name: '검색어 재사용·응답 거절·요청 철회' })).toBeNull()
    expect(view.queryByRole('list')).toBeNull()
  }
  for (const fields of [
    { since: latest.committed_at }, { search: { ...search, granted: 0, stopped: 0 } },
    { classify: { ...classify, wait_ms: -1 } },
  ]) {
    await refresh(report({ ...work, ...fields }))
    expect(view.queryByRole('table')).toBeNull()
    expect(view.queryByRole('list')).toBeNull()
    expect(view.container.textContent).not.toContain('private-keeper')
    expect(numbers(view.getByText('누적 분류').nextElementSibling!)[0]).toBe(history.confirmed)
  }
  await refresh(report(work))
  expect(view.getByRole('list', { name: '철회 사유' })).toBeTruthy()
  await refresh({ owner: { phase: 'reading', work_history: work } })
  expect(view.container.querySelector('dl, data, table, ul, time')).toBeNull()
  expect(view.getByRole('status')).toBeTruthy()
})

it('drops an inconsistent owner history independently of the observed pass', async () => {
  const { owner } = ended({ kind: 'drained' })
  answer = { owner }
  const view = render(html`<${CuratorStatus} />`)
  await view.findByText('직전 정리')
  for (const invalid of [
    { latest: null }, { latest: { ...latest, committed_at: 'unknown' } },
    { batches: 0 }, { batches: 1 }, { confirmed: latest.confirmed + 1 },
  ]) {
    answer = { owner: { ...owner, assignment_history: { ...history, ...invalid },
      last_pass: { ...owner.last_pass, progress: { subjects: 4, confirmed: 4 } } } }
    act(() => { rereadMountedViews() })
    await view.findByText('직전 정리')
    expect(view.queryByText('누적 분류')).toBeNull()
    expect(Array.from(view.container.querySelectorAll('data'), node => Number(node.value))).toEqual([4, 4])
  }
})

it('keeps gaps with their pass through a retry, recovery and reader change', async () => {
  const observed = (classification: Record<string, string>, inventory: unknown, retry = true) => {
    const { owner } = ended(classification)
    return { owner: { ...owner, observation_retry: retry, last_pass: { ...owner.last_pass, inventory } } }
  }
  const gaps = { kind: 'partial', ordinary: 2, source_bound: 1, departures: 3 }
  answer = observed({ kind: 'drained' }, gaps)
  const view = render(html`<${CuratorStatus} />`)
  const counts = () => Array.from(view.container.querySelectorAll('data'), n => Number(n.value))
  const refresh = () => fireEvent.click(view.getByRole('button'))
  const warning = () => view.container.querySelector('.kn-notice--warn')
  const retention = () => view.queryByText(/이전 근거를 철회하지 않습니다/)
  await waitFor(() => expect(counts()).toEqual([2, 1, 3]))
  expect(warning()).not.toBeNull()
  expect(view.getByRole('status').contains(retention())).toBe(true)
  answer = observed({ kind: 'nothing_pending' }, { ...gaps, ordinary: 0, source_bound: 0, causes: [] })
  refresh()
  await waitFor(() => expect(counts()).toEqual([3]))
  expect(warning()).not.toBeNull()
  expect(view.getByRole('status').contains(retention())).toBe(true)
  answer = observed({ kind: 'nothing_pending' }, {
    ...gaps, departures: 0, causes: [{ kind: 'snapshot_read_failed', keepers: 2 }],
  })
  refresh()
  await waitFor(() => expect(counts()).toEqual([2, 1, 2]))
  expect(retention()).toBeNull()
  answer = observed({ kind: 'host_failed', detail: 'fixture' }, { kind: 'not_collected' })
  refresh()
  await view.findByRole('status')
  expect(warning()).not.toBeNull()
  expect(counts()).toEqual([])
  answer = observed({ kind: 'lane_silent' }, { kind: 'collected' })
  refresh()
  await waitFor(() => expect(warning()).not.toBeNull())
  expect(counts()).toEqual([])
  expect(view.queryByRole('status')).toBeNull()
  answer = observed({ kind: 'drained' }, { kind: 'collected' }, false)
  refresh()
  await waitFor(() => expect(view.container.querySelector('time')).not.toBeNull())
  expect(warning()).toBeNull()
  const off = observed({ kind: 'not_asked', reason: 'off', detail: 'fixture' }, gaps)
  const progress = { subjects: 11, confirmed: 0 }
  const disabled = { ...off.owner, last_pass: { ...off.owner.last_pass, progress } }
  answer = { owner: disabled }
  refresh()
  await view.findByRole('note')
  expect(counts()).toEqual([progress.subjects, progress.confirmed, 2, 1, 3])
  expect(view.getByRole('status').contains(retention())).toBe(true)
  expect(warning()).not.toBeNull()
  answer = { owner: { ...disabled, observation_retry: false,
    last_pass: { ...disabled.last_pass, inventory: { kind: 'collected' } } } }
  refresh()
  await waitFor(() => expect(counts()).toEqual([progress.subjects, progress.confirmed]))
  expect(retention()).toBeNull()
  expect(view.queryByRole('note')).toBeNull()
  expect(warning()).toBeNull()
  answer = { owner: { phase: 'idle' } }
  refresh()
  expect(counts()).toEqual([])
  await view.findByRole('status')
  expect(view.container.querySelector('time')).toBeNull()
  expect(warning()).toBeNull()
})

it('keeps the collection behind each count while a new pass runs, recovers and loses scope', async () => {
  const { owner } = ended({ kind: 'drained' })
  const current = {
    kind: 'partial', ordinary: 4, source_bound: 0, departures: 4,
    causes: [{ kind: 'writer_busy', keepers: 3 }, { kind: 'new_reason', keepers: 1 }],
  }
  const prior = {
    kind: 'partial', ordinary: 0, source_bound: 0, departures: 5,
    causes: [
      { kind: 'history_unreadable_entries', keepers: 3 },
      { kind: 'history_head_unconfirmed', keepers: 1 },
      { kind: 'history_sequence_unconfirmed', keepers: 2 },
    ],
  }
  const asking = {
    ...owner, activity: { kind: 'walking_lane', facts: 1 },
    last_pass: { ...owner.last_pass, inventory: prior },
  }
  answer = { owner: { ...asking, current_inventory: current } }
  const view = render(html`<${CuratorStatus} />`)
  const counts = (label: string) => Array.from(
    view.getByText(label).nextElementSibling!.querySelectorAll('data'), n => Number(n.value),
  )
  await view.findByText('이번 수집')
  expect(counts('이번 수집')).toEqual([4, 4, 3, 1])
  expect(counts('직전 수집')).toEqual([5, 3, 1, 2])
  const history = () => view.getByText('직전 수집').nextElementSibling!
  expect(history().textContent).toContain('판독할 수 없는 변경 기록')
  expect(history().textContent).toContain('저장본과 대조할 마지막 기록')
  expect(history().textContent).toContain('변경 이력의 연속성')
  expect(view.container.textContent).not.toContain('new_reason')
  expect(view.container.querySelector('.kn-notice--warn')).not.toBeNull()
  answer = { owner: { ...asking, current_inventory: { kind: 'collected' } } }
  act(() => { rereadMountedViews() })
  await view.findByText('이번 수집')
  expect(counts('이번 수집')).toEqual([])
  expect(counts('직전 수집')).toEqual([5, 3, 1, 2])
  expect(view.container.querySelector('.kn-notice--warn')).toBeNull()
  answer = { owner: { ...owner, current_inventory: current } }
  act(() => { rereadMountedViews() })
  await view.findByText('직전 정리')
  expect(view.container.querySelector('data')).toBeNull()
  expect(view.queryByText('이번 수집')).toBeNull()
  answer = { owner: { ...asking, current_inventory: current, phase: 'asking' } }
  act(() => { rereadMountedViews() })
  await view.findByRole('status')
  expect(view.container.querySelector('dl, data')).toBeNull()
  expect(view.container.textContent).not.toContain('판독할 수 없는 변경 기록')
})

it('attributes only the last withdrawal and drops its reason on a phase-only read', async () => {
  answer = ended({ kind: 'withdrawn', reason: 'read_scope_changed' })
  const view = render(html`<${CuratorStatus} />`)
  const previous = () => view.getByText('직전 정리').nextElementSibling?.textContent
  await view.findByText('직전 정리')
  const denied = previous()
  expect(denied).toContain('읽을 수 있는 범위')
  answer = ended({ kind: 'withdrawn', reason: 'input_committed' })
  act(() => { rereadMountedViews() })
  expect(view.queryByText('직전 정리')).toBeNull()
  await view.findByText('직전 정리')
  expect(previous()).toContain('쓰기 알림')
  expect(previous()).not.toBe(denied)
  const reasons = () => view.queryByRole('list', { name: '직전 요청을 거둔 이유' })
  const continuity = () => view.queryByRole('list', { name: '저장 이력을 확인하지 못한 이유' })
  const refresh = async (reason: string, input_checks: unknown, continuity_checks?: unknown) => {
    answer = ended({ kind: 'withdrawn', reason, input_checks, continuity_checks })
    act(() => { rereadMountedViews() })
    expect(reasons()).toBeNull()
    expect(continuity()).toBeNull()
    await view.findByText('직전 정리')
  }
  await refresh('input_committed', ['neighbor', 'conflict', 'future_input', 'future_check', 'neighbor'])
  expect(reasons()?.querySelectorAll('li')).toHaveLength(3)
  expect(previous()).toContain('비교하려고 찾은 원문')
  expect(previous()).toContain('인용한 충돌')
  expect(previous()).not.toContain('future_input')
  for (const malformed of [[], ['subject', null], { source: 'private' }]) {
    await refresh('input_committed', malformed)
    expect(reasons()).toBeNull()
    expect(previous()).toContain('쓰기 알림')
    expect(previous()).not.toContain('private')
    expect(view.container.querySelector('.kn-notice--warn')).toBeNull()
  }
  await refresh('input_committed', ['continuity'])
  expect(reasons()?.querySelectorAll('li')).toHaveLength(1)
  expect(previous()).toContain('저장 이력')
  expect(previous()).not.toContain('변경 대상')
  expect(continuity()).toBeNull()
  await refresh('input_committed', ['continuity', 'previous_claims'],
    ['read_unverified', 'notice_without_proof', 'read_unverified', 'unpublished_code'])
  expect(reasons()?.querySelectorAll('li')).toHaveLength(2)
  expect(continuity()?.querySelectorAll('li')).toHaveLength(3)
  expect(continuity()?.textContent).toContain('기준 버전')
  expect(continuity()?.textContent).toContain('저장 전후')
  expect(previous()).not.toContain('unpublished_code')
  await refresh('input_committed', ['continuity'], ['read_unverified', { keeper: 'private' }])
  expect(reasons()).not.toBeNull()
  expect(continuity()).toBeNull()
  expect(previous()).not.toContain('private')
  await refresh('input_committed', ['neighbor'], ['read_unverified'])
  expect(continuity()).toBeNull()
  await refresh('read_scope_changed', ['continuity'], ['predecessor_mismatch'])
  expect(continuity()).toBeNull()
  expect(reasons()).toBeNull()
  expect(previous()).toBe(denied)
  answer = ended({ kind: 'withdrawn' })
  fireEvent.click(view.getByRole('button'))
  await view.findByText('직전 정리')
  expect(previous()).not.toContain('쓰기 알림')
  expect(previous()).not.toBe(denied)
  const generic = previous()
  answer = ended({ kind: 'withdrawn', reason: 'future_reason' })
  fireEvent.click(view.getByRole('button'))
  await view.findByText('직전 정리')
  expect(previous()).toBe(generic)
  expect(view.container.querySelector('.kn-notice--warn')).toBeNull()
  await refresh('input_committed', ['subject', 'previous_claims', 'source_bound'])
  expect(reasons()?.querySelectorAll('li')).toHaveLength(3)
  expect(previous()).toContain('분류하려던 기억')
  expect(previous()).toContain('이전 주장')
  expect(previous()).toContain('파일에 연결된 기억')
  await refresh('input_committed', ['continuity'],
    ['disconnected_notices', 'read_outside_chain', 'predecessor_mismatch'])
  expect(continuity()?.querySelectorAll('li')).toHaveLength(3)
  expect(continuity()?.textContent).toContain('수집 후')
  expect(continuity()?.textContent).not.toContain('기준 버전')
  answer = { owner: { phase: 'asking' } }
  act(() => { rereadMountedViews() })
  await view.findByRole('status')
  expect(view.container.querySelector('dl')).toBeNull()
  expect(reasons()).toBeNull()
  expect(continuity()).toBeNull()
})

it('rechecks a slot wait without a memory change and withdraws the prior slot on a scoped read', async () => {
  const waiting = '2026-12-29T14:12:03.000Z'
  const started = '2026-12-29T14:14:08.000Z'
  const slot = 'runtime-fixture-22'
  const walking = (since: string, stage: unknown) => ({
    owner: {
      pending: false, set_aside: 0, last_pass: null,
      activity: { kind: 'walking_lane', facts: 1, visit: { kind: 'search' }, since, stage },
    },
  })
  answer = walking(waiting, { kind: 'waiting_for_slot' })
  const view = render(html`<${CuratorStatus} />`)
  const since = () => view.container.querySelector('time')?.dateTime
  await waitFor(() => expect(since()).toBe(waiting))
  expect(view.container.querySelector('code')).toBeNull()
  expect(view.queryByRole('list')).toBeNull()
  const queues = [
    { slot_ids: [slot, 'another-model'], active: 3, max_slots: 3, already_waiting: 8,
      queue_class: 'background', same_class: 6, priority_run_limit: 4 },
    { slot_ids: ['separate-client'], active: 2, max_slots: 1, already_waiting: 0,
      queue_class: 'background', same_class: 0, priority_run_limit: null },
  ]
  answer = walking(waiting, { kind: 'waiting_for_slot', at_start: { queues, held: 2, postponed: 1 } })
  act(() => { rereadMountedViews() })
  const list = await view.findByRole('list', { name: '대기 직전의 실행 대기열' })
  const identifiers = list.querySelectorAll('details')
  expect(identifiers).toHaveLength(queues.length)
  fireEvent.click(identifiers[0]!.querySelector('summary')!)
  expect(Array.from(identifiers, toggle => toggle.open)).toEqual([true, false])
  expect(Array.from(list.children, row => ({
    ids: Array.from(row.querySelectorAll('code'), code => code.textContent),
    counts: Array.from(row.querySelectorAll('data'), datum => Number(datum.value)),
  }))).toEqual(queues.map(queue => ({
    ids: queue.slot_ids,
    counts: [queue.active, queue.max_slots, queue.already_waiting, queue.same_class,
      ...(queue.priority_run_limit === null ? [] : [queue.priority_run_limit])],
  })))
  expect(since()).toBe(waiting)
  answer = walking(waiting, { kind: 'waiting_for_slot', at_start: {
    queues: [{ ...queues[0], already_waiting: 1, same_class: 2 }], held: 0, postponed: 0,
  } })
  act(() => { rereadMountedViews() })
  await waitFor(() => expect(view.container.querySelector('.kn-notice--warn')).not.toBeNull())
  expect(view.queryByRole('list')).toBeNull()
  expect(view.container.querySelector('code, data')).toBeNull()
  answer = walking(started, { kind: 'http', slot_id: slot })
  fireEvent.click(view.getByRole('button', { name: '공유 기억 정리 상태 새로고침' }))
  await waitFor(() => expect(since()).toBe(started))
  expect(view.queryByRole('list')).toBeNull()
  expect(view.container.querySelectorAll('code')).toHaveLength(1)
  expect(view.container.querySelector('code')?.textContent).toBe(slot)
  let release!: (value: Response) => void
  vi.mocked(fetch).mockReturnValueOnce(new Promise<Response>(resolve => { release = resolve }))
  const button = view.getByRole('button', { name: '공유 기억 정리 상태 새로고침' })
  const disclosure = view.container.querySelector('details')!
  expect(disclosure.open).toBe(false)
  fireEvent.click(disclosure.querySelector('summary')!)
  expect(disclosure.open).toBe(true)
  button.focus()
  fireEvent.click(button)
  const requests = vi.mocked(fetch).mock.calls.length
  expect(button.getAttribute('aria-disabled')).toBe('true')
  fireEvent.click(button)
  expect(vi.mocked(fetch).mock.calls.length).toBe(requests)
  expect(document.activeElement).toBe(button)
  expect(view.container.querySelector('details')).toBeNull()
  expect(view.container.textContent).not.toContain(slot)
  expect(since()).toBeUndefined()
  release(Response.json({ owner: { phase: 'asking' } }))
  await view.findByRole('status')
  expect(document.activeElement).toBe(button)
  expect(button.getAttribute('aria-disabled')).toBe('false')
  expect(view.container.textContent).not.toContain(slot)
  expect(since()).toBeUndefined()
  for (const [url, init] of vi.mocked(fetch).mock.calls) {
    expect(String(url)).toContain('/api/v1/dashboard/workspace-memory-curator')
    expect(init?.method ?? 'GET').toBe('GET')
    expect(init?.cache).toBe('no-store')
  }
})

it('keeps the current search separate from recorded depths and isolates invalid counts', async () => {
  const { owner } = ended({ kind: 'drained' })
  const prior = { per_query: 3, subjects: 4, with_more: 0 }
  const current = { per_query: 1, subjects: 2, with_more: 1 }
  const report = (search_depths: unknown, facts: number, previous: unknown = [prior], original_only = 0) => ({
    owner: { ...owner,
      last_pass: { ...owner.last_pass, progress: { subjects: 8, confirmed: 4 },
        coverage: { original_only: 0, omitted_neighbors: 0, search_depths: previous } },
      activity: { kind: 'walking_lane', facts, visit: { kind: 'classify', other_sources: 2,
        coverage: { original_only, omitted_neighbors: 1, search_depths } } },
    },
  })
  answer = report([current], 2)
  const view = render(html`<${CuratorStatus} />`)
  const row = (title: string) => view.getByText(title).nextElementSibling!
  const values = (node: Element) => Array.from(node.querySelectorAll('data'), n => Number(n.value))
  await view.findByText('비교 자료')
  for (const label of ['비교 자료', '직전 정리']) fireEvent.click(row(label).querySelector('summary')!)
  expect(values(view.getByRole('table', { name: '이번 분류 검색 범위' }))).toEqual([1, 2, 1])
  expect(values(view.getByRole('table', { name: '직전 정리 검색 범위' }))).toEqual([3, 4, 0])
  expect(vi.mocked(fetch)).toHaveBeenCalledTimes(1)
  for (const broken of [[current, current], [{ ...current, with_more: 3 }],
    [{ ...current, per_query: 0 }], [{ ...current, subjects: 7 }], [], null]) {
    answer = report(broken, 4)
    act(() => { rereadMountedViews() })
    await waitFor(() => expect(values(row('비교 자료'))).toEqual([2, 1]))
    expect(values(row('직전 정리').querySelector('table')!)).toEqual([3, 4, 0])
  }
  answer = report([current], 4, [prior], 3)
  act(() => { rereadMountedViews() })
  await waitFor(() => expect(values(row('비교 자료'))).toEqual([2, 3, 1]))
  expect(row('비교 자료').querySelector('details')).toBeNull()
  answer = report([current, prior], 6, [{ ...prior, subjects: 5 }])
  act(() => { rereadMountedViews() })
  await waitFor(() => expect(values(row('비교 자료').querySelector('summary')!)).toEqual([6, 1]))
  expect(row('직전 정리').querySelector('details')).toBeNull()
})

it('refreshes the subject count and only shows retrieved sources during classification', async () => {
  const walking = (facts: number, visit: unknown) => ({
    owner: {
      pending: false, in_flight: true, set_aside: 0, last_pass: null,
      activity: { kind: 'walking_lane', facts, visit },
    },
  })
  answer = walking(5, { kind: 'search' })
  const view = render(html`<${CuratorStatus} />`)
  const counts = (element: Element | null | undefined) =>
    element ? Array.from(element.querySelectorAll('data'), n => Number(n.value)) : []
  const observations = () => ({
    subjects: counts(view.container.querySelector('.kn-curator-status > strong')),
    current: counts(view.queryByText('비교 자료')?.nextElementSibling),
    previous: counts(view.queryByText('직전 정리')?.nextElementSibling),
  })
  await waitFor(() => expect(observations()).toEqual({ subjects: [5], current: [], previous: [] }))
  const coverage = { original_only: 1, omitted_neighbors: 3 }
  answer = walking(2, { kind: 'classify', other_sources: 7, coverage })
  act(() => { rereadMountedViews() })
  await waitFor(() => expect(observations()).toEqual({ subjects: [2], current: [7, 1, 3], previous: [] }))
  expect(view.queryByRole('list')).toBeNull()
  const { owner } = ended({ kind: 'drained' })
  const previous = { ...owner.last_pass, coverage: { ...coverage, search_problems: ['busy'] } }
  const show = async (search_problems: unknown, original_only = 1) => {
    const { owner: active } = walking(2, { kind: 'classify', other_sources: 7,
      coverage: { ...coverage, original_only, search_problems } })
    answer = { owner: { ...active, last_pass: previous } }
    act(() => { rereadMountedViews() })
    await waitFor(() => expect(observations()).toEqual({
      subjects: [2], current: [7, ...(original_only ? [original_only] : []), 3], previous: [1, 3],
    }))
  }
  const activeList = () => view.queryByRole('list', { name: '이번 분류에서 원문만 검색한 이유' })
  const priorList = () => view.getByRole('list', { name: '직전 정리에서 원문만 검색한 이유' })
  const unknown = 'private-provider-failure'
  await show(['http_429', 'invalid_plan', 'http_429', unknown, 'future_reason'])
  expect(activeList()?.querySelectorAll('li')).toHaveLength(3)
  expect(activeList()?.textContent).toContain('HTTP 429')
  expect(view.container.textContent).not.toContain(unknown)
  expect(priorList().querySelectorAll('li')).toHaveLength(1)
  expect(priorList().textContent).not.toContain('HTTP 429')
  for (const malformed of [null, [], { code: 'http_429' }, ['http_429', 0]]) {
    await show(malformed)
    expect(activeList()).toBeNull()
    expect(priorList()).toBeTruthy()
  }
  await show(['http_429'], 0)
  expect(activeList()).toBeNull()
  answer = { owner: { ...owner, last_pass: previous } }
  act(() => { rereadMountedViews() })
  await waitFor(() => expect(observations()).toEqual({ subjects: [], current: [], previous: [1, 3] }))
  expect(priorList().querySelectorAll('li')).toHaveLength(1)
  answer = walking(1, { kind: 'search' })
  act(() => { rereadMountedViews() })
  await waitFor(() => expect(observations()).toEqual({ subjects: [1], current: [], previous: [] }))
  expect(view.queryByRole('list')).toBeNull()
})
