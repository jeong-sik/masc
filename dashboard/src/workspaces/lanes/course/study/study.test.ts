import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../../../core/auth'
import { patchbayCoursePath, patchbayStudyPath } from '../../../../routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../../../../routes/router'
import { makeSignedInSession } from '../../../../test-support/auth-session'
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
  const observe = (revision: string, state: string, value?: string, cost?: string) => {
    input('새 상태', state)
    input('대상 판본', revision)
    input('근거 참조', 'receipt-' + revision)
    if (value !== undefined) {
      input('사람의 검토와 재작업 시간 (분)', value)
      input('품질 확인', 'clear')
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
  press('과거 기록 비교')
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
