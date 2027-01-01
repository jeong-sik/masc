import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../../../core/auth'
import { patchbayCoursePath, patchbayStudyPath } from '../../../../routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../../../../routes/router'
import { makeSignedInSession } from '../../../../test-support/auth-session'
import { chosenPassage, referenceOf } from '../../../../patchbay/study-reference'
import { routed } from '../../../../test-support/routed-screen'
import { PatchbayCourse } from '../index'
import * as store from './workspace'
import type { Study } from './ledger'

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'worker' })
})
afterEach(() => {
  cleanup()
  bumpSessionEpoch()
  resetAuthStateForTests()
  vi.restoreAllMocks()
})

function mount() {
  resetRouterForTests(patchbayCoursePath('55'))
  const page = render(routed(PatchbayCourse, { subroute: 'course', onNavigate: navigate, onInspect: vi.fn() }))
  const link = page.getByRole('link', { name: '업무 성과 비교' })
  act(() => { navigate(link.getAttribute('href')!.slice(1)) })
  const input = (name: string, value: string) => fireEvent.change(page.getByLabelText(name), { target: { value } })
  const press = (name: string) => fireEvent.click(page.getByRole('button', { name }))
  const submit = (name: string) => fireEvent.submit(page.getByRole('form', { name }))
  const register = (id: string, arm: 'baseline' | 'candidate' | null, origin = 'live') => {
    input('업무 ID', id)
    input('입력 구분', origin)
    if (arm) input('관찰한 집단', arm)
    submit('업무 등록')
  }
  const observe = (revision: string, state: string, value?: string, cost?: string, quality = 'clear') => {
    input('새 상태', state)
    input('대상 판본', revision)
    input('근거 참조', 'receipt-' + revision)
    if (value !== undefined) {
      input('사람의 검토와 재작업 시간 (분)', value)
      input('품질 확인', quality)
    }
    if (cost !== undefined) input('누적 비용 (원)', cost)
    submit('근거 기록')
  }
  const exported = vi.spyOn(store, 'downloadStudy').mockImplementation(() => {})
  const file = () => {
    press('기록 내보내기')
    return exported.mock.calls.at(-1)![0]
  }
  const upload = (text: () => Promise<string>) =>
    fireEvent.change(page.container.querySelector('input[type=file]')!, { target: { files: [{ text }] } })
  return { page, input, submit, press, register, observe, file, upload }
}

it('keeps assignment across revisions and in-app navigation, isolates the next session and never calls the rack', () => {
  const fetch = vi.spyOn(globalThis, 'fetch')
  const { page, submit, register, observe, file } = mount()
  submit('비교 계획')
  register('repo/pr-42', null)
  const assignment = file().entries[0]!
  expect(['baseline', 'candidate']).toContain(assignment.arm)
  observe('first', 'approved')
  observe('second', 'revoked')
  register(' repo/pr-42 ', null)
  expect(page.getByRole('alert')).toBeTruthy()
  act(() => { navigate(patchbayStudyPath('01')) })
  expect(page.getByRole('form', { name: '비교 계획' })).toBeTruthy()
  act(() => { navigate(patchbayStudyPath('55')) })
  const rows = file().entries
  expect(rows).toHaveLength(1)
  expect(rows[0]!.arm).toBe(assignment.arm)
  expect(rows[0]!.history.map(({ state, revision }) => [state, revision])).toEqual([['approved', 'first'], ['revoked', 'second']])
  expect(currentRoute.value.query).toEqual({ lesson: '55', study: 'outcomes' })
  act(() => { bumpSessionEpoch() })
  expect(page.getByRole('form', { name: '비교 계획' })).toBeTruthy()
  expect(store.current('55')).toBeUndefined()
  expect(fetch).not.toHaveBeenCalled()
})

it('draws once per work item within each origin and shows the next editable field after a change', () => {
  const { page, register, submit, file, observe } = mount()
  submit('비교 계획')
  expect(document.activeElement).toBe(page.getByLabelText('업무 ID'))
  const random = vi.spyOn(crypto, 'getRandomValues')
    .mockReturnValueOnce(Uint8Array.of(0)).mockReturnValueOnce(Uint8Array.of(255))
    .mockImplementationOnce(() => { throw new Error('unavailable') })
  register('session', null)
  observe('first', 'executed')
  expect(document.activeElement).toBe(page.getByLabelText('새 상태'))
  expect(page.getByText(/실행 근거를 추가했습니다/)).toBeTruthy()
  register('session', null)
  expect(page.getByRole('alert').textContent).toContain('운영에 같은 업무 ID')
  register('session', null, 'practice')
  expect(random).toHaveBeenCalledTimes(2)
  expect(file().entries.map(r => [r.origin, r.arm, r.history.length])).toEqual([
    ['live', 'baseline', 1], ['practice', 'candidate', 0],
  ])
  register('incomplete', null)
  expect(page.getByRole('alert').textContent).toContain('무작위 배정')
  expect(file().entries).toHaveLength(2)
})

it('keeps known harm across rework, withdrawal and unassessed changes until explicitly corrected', () => {
  const { page, press, register, observe, submit } = mount()
  press('과거 기록 비교')
  submit('비교 계획')
  register('case', 'candidate')
  const quality = () => within(page.getByRole('region', { name: '추가 지원' }))
    .getByText('문제 발생 / 평가').nextElementSibling!.textContent
  observe('first', 'accepted', '8', '12345678', 'harm')
  expect(quality()).toContain('1 / 1')
  expect(page.getAllByText(/12,345,678 원/).length).toBeGreaterThan(0)
  for (const state of ['rework', 'revoked', 'executed']) {
    observe(state, state)
    expect(quality()).toContain('1 / 1')
    expect(page.getByText('측정 0 / 등록 1건')).toBeTruthy()
  }
  observe('new', 'assessed', '10', undefined, 'unknown')
  expect(quality()).toContain('1 / 1')
  observe('corrected', 'assessed', '10')
  expect(quality()).toContain('0 / 1')
  observe('first', 'approved')
  expect(quality()).toContain('1 / 1')
  observe('first', 'accepted', '9')
  expect(quality()).toContain('0 / 1')
})

it('keeps small nonzero differences visible in user-selected units', () => {
  const { page, press, register, observe, submit } = mount()
  press('과거 기록 비교')
  submit('비교 계획')
  register('a', 'baseline')
  observe('a', 'assessed', '0.0001')
  register('b', 'candidate')
  observe('b', 'assessed', '0.00014')
  expect(page.getByText(/0.00004 분 높습니다/)).toBeTruthy()
})

it('expires clean assessments on rework, retraction and change of revision, including after reimport', async () => {
  const { page, submit, press, register, observe, file, upload } = mount()
  press('과거 기록 비교')
  submit('비교 계획')
  register('case', 'candidate')
  const pending = () => within(page.getByRole('region', { name: '추가 지원' }))
    .getByText('품질 확인 필요').nextElementSibling!.textContent
  for (const state of ['revoked', 'rework', 'unknown']) {
    observe('a', 'accepted', '2')
    observe('a', 'executed')
    expect(pending()).toBe('0건')
    observe('a', state)
    observe('a', 'approved')
    expect(pending()).toBe('1건')
  }
  observe('a', 'accepted', '3')
  observe('b', 'approved')
  expect(pending()).toBe('1건')
  observe('a', 'approved')
  expect(pending()).toBe('1건')
  observe('a', 'assessed', '5')
  expect(pending()).toBe('0건')
  observe('a', 'assessed', '5', undefined, 'unknown')
  expect(pending()).toBe('1건')
  const snapshot = file()
  press('비교 닫기')
  press('이 탭의 비교 기록 지우기')
  upload(async () => JSON.stringify(snapshot))
  await page.findByRole('form', { name: '업무 등록' })
  expect(pending()).toBe('1건')
  expect(page.getByText(/품질을 확정할 수 없습니다/)).toBeTruthy()
  expect(file()).toEqual(snapshot)
})

it('rounds the displayed means without rounding the records or ranking identical displays', () => {
  const { page, submit, press, register, observe, file } = mount()
  press('과거 기록 비교')
  submit('비교 계획')
  for (const value of ['1', '2', '2']) {
    register('row-' + file().entries.length, 'baseline')
    observe('same', 'assessed', value)
  }
  register('candidate', 'candidate')
  observe('same', 'assessed', '1.66667')
  const report = within(page.getByRole('region', { name: '집단별 비교' }))
  expect(report.getAllByText('1.6667 분')).toHaveLength(2)
  expect(report.getByText(/표시 정밀도에서 두 집단의 평균이 같습니다/)).toBeTruthy()
  expect(file().entries.at(-1)?.history[0]).toMatchObject({ value: 1.66667 })
})

it.each([3, 0.1])('does not claim a difference for unequal sample sizes at %s', async value => {
  const { page, press, register, observe, file, submit, upload } = mount()
  press('과거 기록 비교')
  submit('비교 계획')
  register('first', 'baseline')
  observe('result', 'assessed', String(value))
  const sample = file()
  const entries = Array.from({ length: 10 }, (_, i) => ({
    ...sample.entries[0], id: 'case-' + i, arm: i < 3 ? 'baseline' : 'candidate',
  }))
  press('비교 닫기')
  press('이 탭의 비교 기록 지우기')
  upload(async () => JSON.stringify({ ...sample, entries }))
  expect(await page.findByText(/두 집단의 평균이 같습니다/)).toBeTruthy()
})

it('retains missing cases, separates simulations and withdraws a superseded measurement from the comparison', async () => {
  const { page, press, register, observe, file, submit, upload } = mount()
  press('과거 기록 비교')
  submit('비교 계획')
  register('case-a', 'baseline')
  observe('base', 'accepted', '12', '0')
  register('case-b', 'candidate')
  observe('b1', 'executed')
  const report = () => within(page.getByRole('region', { name: '집단별 비교' }))
  const cohort = (name: string) => within(report().getByRole('region', { name }))
  expect(cohort('기존 절차').getByText('0 원')).toBeTruthy()
  expect(cohort('추가 지원').getByText('미확인')).toBeTruthy()
  expect(cohort('추가 지원').getByText('측정 0 / 등록 1건')).toBeTruthy()
  observe('b2', 'declined', '8', '5')
  expect(report().getByText(/4 분 낮습니다/)).toBeTruthy()
  register('simulated', 'candidate', 'practice')
  observe('demo', 'accepted', '500')
  expect(cohort('추가 지원').getByText('500 분')).toBeTruthy()
  press('운영 · 2')
  expect(report().getByText(/4 분 낮습니다/)).toBeTruthy()
  expect(cohort('추가 지원').getByText('5 원')).toBeTruthy()
  fireEvent.change(page.getByLabelText('등록한 업무'), { target: { value: 'case-b' } })
  observe('b3', 'revoked')
  expect(report().queryByText(/4 분 낮습니다/)).toBeNull()
  expect(cohort('추가 지원').getByText('측정 0 / 등록 1건')).toBeTruthy()
  const snapshot = file()
  press('비교 닫기')
  press('이 탭의 비교 기록 지우기')
  upload(async () => JSON.stringify(snapshot))
  await page.findByRole('form', { name: '업무 등록' })
  expect(file()).toEqual(snapshot)
  const study: Study = file()
  expect(study.entries.find(x => x.id === 'case-b')!.history.map(item => item.evidence))
    .toEqual(['receipt-b1', 'receipt-b2', 'receipt-b3'])
})

it('rejects foreign, duplicated and mislabelled imports and forgets pending reads on session change', async () => {
  const { page, press, submit, register, file, upload } = mount()
  submit('비교 계획')
  register('one', null, 'unknown')
  const data = file()
  const row = data.entries[0]!
  press('비교 닫기')
  press('이 탭의 비교 기록 지우기')
  for (const broken of [
    { ...data, recipe: '01' }, { ...data, entries: [row, row] },
    { ...data, entries: [{ ...row, origin: 'maybe' }] },
    { ...data, entries: [{ ...row, history: [{
      at: row.registeredAt, revision: 'b', evidence: 'r', cost: null, state: 'approved', value: 100,
    }] }] },
  ]) {
    await act(async () => { upload(async () => JSON.stringify(broken)) })
    expect(page.getByRole('alert')).toBeTruthy()
    expect(store.current('55')).toBeUndefined()
  }
  let answer!: (body: string) => void
  upload(() => new Promise<string>(resolve => { answer = resolve }))
  act(() => { bumpSessionEpoch() })
  await act(async () => { answer(JSON.stringify(data)) })
  expect(store.current('55')).toBeUndefined()
  expect(page.getByRole('form', { name: '비교 계획' })).toBeTruthy()
})

it('uses the chosen metric and separates a completed simulation from real adoption and measured costs', () => {
  const { page, press, input, submit, register, file } = mount()
  act(() => { navigate(patchbayStudyPath('101')) })
  expect(page.getByRole('button', { name: '과거 기록 비교' }).getAttribute('aria-pressed')).toBe('true')
  expect(page.getByDisplayValue('기준 지수')).toBeTruthy()
  input('기준 집단', '지수')
  input('비교 집단', '가설')
  submit('비교 계획')
  for (const [id, arm, value] of [['index', 'baseline', '0'], ['hypothesis', 'candidate', '-2.5']] as const) {
    register(id, arm, 'practice')
    input('새 상태', 'assessed')
    input('대상 판본', 'as-of')
    input('근거 참조', 'report-' + id)
    input('누적 총수익률 (%)', value)
    submit('근거 기록')
  }
  const report = within(page.getByRole('region', { name: '집단별 비교' }))
  expect(report.getByText(/2.5 %p 낮습니다/)).toBeTruthy()
  expect(report.getAllByText('0 / 0')).toHaveLength(2)
  expect(file().entries.every(item => item.origin === 'practice')).toBe(true)
  press('운영 · 0')
  expect(report.queryByText(/2.5 %p/)).toBeNull()
})

function captured() {
  const ref = referenceOf({
    patchId: 'dispatch', cableId: 'announce', fromJack: 'domain:tasks.out.task_submitted', toJack: 'keeper:k.in.inbox',
  }, {
    at: 1712345678, subjectKey: 'private-subject', channelId: 'private-channel', keeperName: 'k', inQueue: null,
    event: { ref: 'd'.repeat(64), verificationId: 'private-review', history: null }, patchRevision: null,
    outcome: { kind: 'undelivered', reason: 'receiver_refused', detail: 'private-detail' },
  })
  if (!ref) throw new Error('expected a linkable line')
  return ref
}

it('links an explicitly selected receipt once, keeping measurements, assignment and source separate', async () => {
  const { page, submit, register, observe, file, press, upload } = mount()
  press('과거 기록 비교')
  submit('비교 계획')
  register('one', 'baseline', 'practice')
  observe('first', 'assessed', '15', '0')
  const before = file()
  const line = captured()
  act(() => { chosenPassage.value = line })
  expect(file()).toEqual(before)
  press('이 업무에 신호 연결')
  expect(chosenPassage.value).toBeNull()
  expect(page.getByText('15 분')).toBeTruthy()
  const recorded = file()
  expect(recorded.format).toBe('masc.patchbay.study.v2')
  expect(page.getByText(/내보내기 형식 · v2/)).toBeTruthy()
  expect(recorded.entries).toEqual([{ ...before.entries[0], passages: [line] }])
  expect(JSON.stringify(recorded)).not.toContain('private-')
  const toggle = page.getByRole('button', { name: '비교 닫기' })
  toggle.focus()
  fireEvent.click(toggle)
  expect(page.getByRole('button', { name: '계속 작성' })).toBe(toggle)
  expect(document.activeElement).toBe(toggle)
  expect(toggle.getAttribute('aria-expanded')).toBe('true')
  fireEvent.click(toggle)
  expect(page.queryByRole('button', { name: '이 탭의 비교 기록 지우기' })).toBeNull()
  expect(file()).toEqual(recorded)
  register('second', 'candidate')
  act(() => { chosenPassage.value = line })
  press('이 업무에 신호 연결')
  expect(page.getByRole('alert').textContent).toContain('이미 연결')
  expect(file().entries[1]?.passages).toBeUndefined()
  press('비교 근거 선택 해제')
  press('비교 닫기')
  press('이 탭의 비교 기록 지우기')
  const row = recorded.entries[0]!
  for (const invalid of [
    { ...recorded, format: before.format },
    { ...recorded, entries: [{ ...row, passages: [{ ...line, event: 'bad' }] }] },
    { ...recorded, entries: [{ ...row, passages: [{ ...line, subjectKey: 'private-subject' }] }] },
    { ...recorded, entries: [row, { ...row, id: 'two' }] },
  ]) {
    await act(async () => { upload(async () => JSON.stringify(invalid)) })
    expect(store.current('55')).toBeUndefined()
    expect(page.getByRole('alert')).toBeTruthy()
  }
  upload(async () => JSON.stringify(recorded))
  await page.findByRole('form', { name: '업무 등록' })
  expect(file()).toEqual(recorded)
  const links = within(page.getByRole('region', { name: '업무의 신호 근거' }))
  fireEvent.click(links.getByText(/전달 안 됨 · /))
  fireEvent.click(links.getByText('경로와 식별값'))
  expect(links.getByText('미기록')).toBeTruthy()
  press('업무에서 신호 연결 해제')
  expect(file()).toEqual(before)
  expect(page.getByText('내보내기 형식 · v1')).toBeTruthy()
  press('비교 닫기')
  press('이 탭의 비교 기록 지우기')
  upload(async () => JSON.stringify({ ...recorded, entries: [{ ...row, passages: [] }] }))
  await page.findByRole('form', { name: '업무 등록' })
  expect(file()).toEqual(before)
  act(() => { chosenPassage.value = line })
  act(() => { bumpSessionEpoch() })
  expect(chosenPassage.value).toBeNull()
  expect(page.queryByRole('region', { name: '연결할 신호' })).toBeNull()
})

it('does not discard a link in another origin when the visible case is unlinked', () => {
  const { page, press, submit, register, file } = mount()
  press('과거 기록 비교')
  submit('비교 계획')
  const one = captured()
  const other = { ...one, keeper: 'another-receiver' }
  register('same', 'baseline', 'live')
  act(() => { chosenPassage.value = one })
  press('이 업무에 신호 연결')
  register('same', 'candidate', 'practice')
  act(() => { chosenPassage.value = other })
  press('이 업무에 신호 연결')
  fireEvent.click(page.getByText(/전달 안 됨 · /))
  press('업무에서 신호 연결 해제')
  const partial = file()
  expect(partial.format).toBe('masc.patchbay.study.v2')
  expect(partial.entries[0]?.passages).toEqual([one])
  expect(partial.entries[1]).not.toHaveProperty('passages')
  press('운영 · 1')
  fireEvent.click(page.getByText(/전달 안 됨 · /))
  press('업무에서 신호 연결 해제')
  expect(file().format).toBe('masc.patchbay.study.v1')
})
