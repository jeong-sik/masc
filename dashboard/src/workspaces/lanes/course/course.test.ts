import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { parse } from 'smol-toml'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import * as clipboard from '../../../components/common/copyable-code'
import { authSession, resetAuthStateForTests } from '../../../core/auth'
import { inJack } from '../../../lib/patchbay-address'
import { forgetUnsavedPatch, keepUnsavedPatch, unsavedPatch } from '../../../patchbay/patchbay-drafts'
import { createEmptyPatch, newCable } from '../../../patchbay/patchbay-model'
import { patchbayCoursePath, patchbayPracticePath } from '../../../routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../../../routes/router'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { routed } from '../../../test-support/routed-screen'
import { workspaceEntry } from '../../registry'
import { panelTemplate } from '../patchbay-panel.test-fixture'
import { recipes, type Recipe } from '../recipes/catalog'
import * as activities from './activity'
import { buildLessonDiagram } from './diagram-model'
import { PatchbayCourse } from './index'
import { lessons } from './syllabus'

const { activity, grade, ports } = activities
const account = makeSignedInSession({ role: 'worker' })
function mount(id?: string) {
  resetRouterForTests(patchbayCoursePath(id))
  return render(routed(PatchbayCourse, { subroute: 'course', onNavigate: navigate, onInspect: vi.fn() }))
}

function follow(link: HTMLElement) {
  const href = link.getAttribute('href')
  if (!href?.startsWith('#')) throw new Error('Not a Dashboard address')
  act(() => { navigate(href.slice(1)) })
}

function wireFor(page: ReturnType<typeof mount>, role: string) {
  const id = page.getByLabelText(role).closest<HTMLElement>('[data-cable-id]')!.dataset.cableId
  return page.getByTestId(`course-wire-${id}`)
}

describe('Patchbay course', () => {
  beforeEach(() => {
    authSession.value = account
    window.localStorage.clear()
  })
  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    window.localStorage.clear()
    forgetUnsavedPatch()
    resetAuthStateForTests()
  })

  it('opens as a member screen without live workflows, grades both answers and isolates progress by reader', async () => {
    const fetch = vi.spyOn(globalThis, 'fetch')
    const page = mount()
    const route = currentRoute.value
    expect(route).toMatchObject({ access: 'member', subroute: 'course' })
    const entry = workspaceEntry(route)
    await entry.preloadWorkspace?.()
    expect(entry.preloadSubroute).toBeUndefined()
    expect(page.getByRole('link', { name: /첫 배선 실습/ }).getAttribute('href')).toBe('#' + patchbayPracticePath('course-1'))
    const progress = () => (page.getByRole('progressbar') as HTMLProgressElement).value
    expect(progress()).toBe(0)
    follow(page.getByTestId('course-start'))
    const submit = () => page.getByRole('button', { name: '정답과 해설 확인' }) as HTMLButtonElement
    fireEvent.click(page.getByLabelText('다음 당직'))
    expect(submit().disabled).toBe(true)
    fireEvent.click(page.getAllByRole('radio')[0]!)
    fireEvent.click(submit())
    expect(page.getByRole('status').dataset.passed).toBe('false')
    follow(page.getByRole('link', { name: '강좌 목록으로' }))
    expect(progress()).toBe(0)
    follow(page.getByTestId('course-start'))
    fireEvent.click(page.getByLabelText('당직 책임'))
    fireEvent.click(page.getAllByRole('radio')[1]!)
    fireEvent.click(submit())
    expect(page.getByRole('status').dataset.passed).toBe('false')
    fireEvent.click(page.getByLabelText('당직 책임'))
    expect(page.queryByRole('status')).toBeNull()
    fireEvent.click(page.getByLabelText('다음 당직'))
    fireEvent.click(submit())
    expect(page.getByRole('status').dataset.passed).toBe('true')
    expect(document.activeElement).toBe(page.getByRole('status'))
    follow(page.getByRole('link', { name: /다음 강의/ }))
    expect(currentRoute.value.query.lesson).toBe('01')
    expect(submit().disabled).toBe(true)
    follow(page.getByRole('link', { name: '강좌 목록으로' }))
    expect(progress()).toBe(1)
    expect(page.getByTestId('course-start').getAttribute('href')).toBe('#' + patchbayCoursePath('01'))
    for (const session of [makeSignedInSession({ workspaceId: 'east' }), makeSignedInSession({ accountId: 'peer' })]) {
      act(() => { authSession.value = session })
      expect(progress()).toBe(0)
    }
    act(() => { authSession.value = account })
    expect(progress()).toBe(1)
    fireEvent.click(page.getByRole('button', { name: '진도 초기화' }))
    fireEvent.click(page.getByRole('button', { name: '취소' }))
    expect(progress()).toBe(1)
    fireEvent.click(page.getByRole('button', { name: '진도 초기화' }))
    fireEvent.click(page.getByRole('button', { name: '이 계정의 진도 지우기' }))
    expect(progress()).toBe(0)
    expect(fetch).not.toHaveBeenCalled()
  })

  it('compares busy with unknown, edits the very same disabled example, and leaves the rack untouched', () => {
    const prior = createEmptyPatch('kept')
    keepUnsavedPatch(prior, true)
    const fetch = vi.spyOn(globalThis, 'fetch')
    const page = mount('01')
    const answer = (role: string) => fireEvent.click(page.getByLabelText(role))
    answer('법무 검토 · 대체')
    answer('재무 검토')
    fireEvent.click(page.getAllByRole('radio')[0]!)
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    expect(page.getByRole('status').dataset.passed).toBe('true')
    fireEvent.click(page.getByRole('button', { name: /배선도에서 조건 비교/ }))
    const comparison = page.getByRole('region', { name: '조건 비교' })
    expect(document.activeElement).toBe(comparison)
    const wire = (role: string) => wireFor(page, role)
    const roster = (value: string) => fireEvent.change(page.getByTestId('course-roster'), { target: { value } })
    const members = (team: string) => page.getByTestId('course-target-group:' + team).querySelectorAll('[data-member]')
    roster('current')
    expect(wire('법무 검토').dataset.verdict).toBe('open')
    expect(wire('법무 검토 · 대체').dataset.verdict).toBe('closed')
    const legal = wire('법무 검토')
    const delta = comparison.querySelector<HTMLElement>(`.pc-delta[data-cable-id="${legal.dataset.cableId}"]`)!
    expect(delta.dataset).toMatchObject({ before: 'closed', after: 'open' })
    fireEvent.click(legal)
    expect(legal.getAttribute('aria-pressed')).toBe('true')
    expect((page.getByLabelText('법무 검토') as HTMLInputElement).checked).toBe(false)
    roster('unknown')
    expect(delta.dataset).toMatchObject({ before: 'closed', after: 'dynamic' })
    expect(members('legal')).toHaveLength(0)
    expect(members('finance').length).toBeGreaterThan(0)
    expect(wire('법무 검토').dataset.verdict).toBe('dynamic')
    expect(wire('법무 검토 · 대체').dataset.verdict).toBe('dynamic')
    expect(wire('재무 검토').dataset.verdict).toBe('open')
    fireEvent.change(page.getByTestId('course-goal'), { target: { value: '' } })
    expect(wire('법무 검토').dataset.verdict).toBe('outside')
    expect(wire('재무 검토').dataset.verdict).toBe('outside')
    fireEvent.click(page.getByRole('button', { name: '문제 조건 복원' }))
    expect(wire('법무 검토').dataset.verdict).toBe('closed')
    expect(wire('법무 검토 · 대체').dataset.verdict).toBe('open')
    expect(wire('법무 검토').getAttribute('aria-pressed')).toBe('false')
    fireEvent.change(page.getByTestId('course-goal'), { target: { value: 'unread' } })
    expect(wire('법무 검토').dataset.verdict).toBe('closed')
    expect(wire('법무 검토 · 대체').dataset.verdict).toBe('links-unread')
    roster('current')
    expect(wire('법무 검토').dataset.verdict).toBe('links-unread')
    expect(wire('법무 검토 · 대체').dataset.verdict).toBe('closed')
    fireEvent.click(page.getByRole('button', { name: /내 답으로 돌아가기/ }))
    expect(document.activeElement).toBe(page.getByRole('status'))
    expect(page.getByRole('status').dataset.passed).toBe('true')
    fireEvent.click(page.getByRole('button', { name: '이 배선으로 실습하기' }))
    const lab = within(page.getByRole('region', { name: '배선 실습' }))
    expect((lab.getByTestId('recipe-to-0') as HTMLSelectElement).value).toBe('group:legal')
    fireEvent.change(lab.getByTestId('recipe-to-1'), { target: { value: 'keeper:desk-2' } })
    fireEvent.click(lab.getByTestId('recipe-trial'))
    expect(lab.getByTestId('recipe-conditions').querySelectorAll('[data-effect="open"]')).toHaveLength(2)
    fireEvent.click(lab.getByTestId('recipe-apply'))
    const packet = parse(lab.getByTestId('course-draft').textContent!)
    expect(packet.patch).toMatchObject({ enabled: false, operator_authority: false })
    expect(packet.cables).toContainEqual(expect.objectContaining({ to: inJack('keeper:desk-2', 'inbox'), when: 'goal:rollout' }))
    fireEvent.click(lab.getByRole('button', { name: '배선 수정으로 돌아가기' }))
    fireEvent.click(lab.getByTestId('recipe-back'))
    fireEvent.click(lab.getByRole('button', { name: '이어서 실습하기' }))
    expect((lab.getByTestId('recipe-to-1') as HTMLSelectElement).value).toBe('keeper:desk-2')
    fireEvent.change(lab.getByTestId('recipe-from-0'), { target: { value: 'group:ops.out.task_submitted' } })
    fireEvent.change(lab.getByTestId('recipe-from-1'), { target: { value: 'keeper:ops-desk.out.task_submitted' } })
    fireEvent.click(lab.getByTestId('recipe-trial'))
    const active = () => lab.getByTestId('recipe-conditions').querySelectorAll('[data-effect="open"]').length
    expect(active()).toBe(1)
    fireEvent.change(lab.getByTestId('recipe-trial-from'), { target: { value: 'keeper:ops-desk.out.task_submitted' } })
    expect(active()).toBe(2)
    expect(unsavedPatch()?.patch).toEqual(prior)
    expect(fetch).not.toHaveBeenCalled()
  })

  it('keeps the Switch internal, counts a stalled rejection twice and never counts an empty answer as none', () => {
    const page = mount('55')
    const submit = () => page.getByRole('button', { name: '정답과 해설 확인' }) as HTMLButtonElement
    fireEvent.click(page.getByLabelText('수정 조정'))
    fireEvent.click(page.getAllByRole('radio')[0]!)
    fireEvent.click(submit())
    expect(page.getByRole('status').dataset.passed).toBe('false')
    fireEvent.click(page.getByLabelText('기술 책임'))
    fireEvent.click(submit())
    expect(page.getByRole('status').dataset.passed).toBe('true')
    act(() => { navigate(patchbayCoursePath('82')) })
    fireEvent.click(page.getAllByRole('radio')[1]!)
    expect(submit().disabled).toBe(true)
    fireEvent.click(page.getByLabelText('지식 정리'))
    fireEvent.click(page.getByLabelText('열리는 경로 없음'))
    expect((page.getByLabelText('지식 정리') as HTMLInputElement).checked).toBe(false)
    fireEvent.click(submit())
    expect(page.getByRole('status').dataset.passed).toBe('true')
    fireEvent.click(page.getByRole('button', { name: /배선도에서 조건 비교/ }))
    fireEvent.change(page.getByTestId('course-goal'), { target: { value: 'rollout' } })
    expect(page.getByTestId('course-diagram').querySelector('.pc-wire-card[data-verdict="open"]')).not.toBeNull()
    expect((page.getByLabelText('열리는 경로 없음') as HTMLInputElement).checked).toBe(true)
  })

  it('traces the actual Switch entry, stops at unread links and leaves a wrong prediction unsolved', () => {
    const page = mount('55')
    fireEvent.click(page.getByLabelText('통합 담당'))
    fireEvent.click(page.getAllByRole('radio')[0]!)
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    fireEvent.click(page.getByRole('button', { name: /배선도에서 조건 비교/ }))
    const change = (field: string, value: string) => fireEvent.change(page.getByTestId(field), { target: { value } })
    const verdict = (role: string) => wireFor(page, role).dataset.verdict
    const entry = () => page.getByTestId('course-diagram-switch').dataset.verdict
    change('course-goal', 'unread')
    expect(entry()).toBe('links-unread')
    expect(verdict('수정 조정')).toBe('upstream')
    expect(verdict('기술 책임')).toBe('links-unread')
    expect(verdict('통합 담당')).toBe('other')
    change('course-goal', 'elsewhere')
    expect(entry()).toBe('outside')
    expect(verdict('기술 책임')).toBe('outside')
    change('course-goal', 'rollout')
    change('course-event', 'domain:verifier.out.verdict_rejected')
    expect(entry()).toBe('open')
    expect(verdict('수정 조정')).toBe('open')
    expect(verdict('기술 책임')).toBe('other')
    change('course-event', 'domain:verifier.out.verdict_approved')
    expect(verdict('통합 담당')).toBe('open')
    expect(page.getByRole('status').dataset.passed).toBe('false')
    fireEvent.click(page.getByLabelText('기술 책임'))
    expect(page.queryByRole('region', { name: '조건 비교' })).toBeNull()
    expect(entry()).toBeUndefined()
    follow(page.getByRole('link', { name: '강좌 목록으로' }))
    expect((page.getByRole('progressbar') as HTMLProgressElement).value).toBe(0)
  })

  it('can test an unwired sibling even when every role listens to the same output', () => {
    const page = mount('10')
    for (const role of ['인사 운영', '장비 준비']) fireEvent.click(page.getByLabelText(role))
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    fireEvent.click(page.getByRole('button', { name: /배선도에서 조건 비교/ }))
    fireEvent.change(page.getByTestId('course-event'), { target: { value: 'addon:operations/incoming.out.action_completed:report' } })
    expect(wireFor(page, '인사 운영').dataset.verdict).toBe('other')
    expect(wireFor(page, '장비 준비').dataset.verdict).toBe('other')
    expect(page.queryByTestId('course-goal')).toBeNull()
    expect(page.getByTestId('course-diagram').querySelector('[data-incoming=true]')).toBeNull()
    act(() => { navigate(patchbayCoursePath('01')) })
    expect(page.queryByTestId('course-event')).toBeNull()
    expect(page.getByTestId('course-diagram').querySelector('[data-verdict]')).toBeNull()
  })

  it('hears a submission by a QA member on the workspace cable, without ringing the QA failure cable', () => {
    const page = mount('25')
    fireEvent.click(page.getByLabelText('정책 비교'))
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    fireEvent.click(page.getByRole('button', { name: /배선도에서 조건 비교/ }))
    const signal = page.getByTestId('course-event') as HTMLSelectElement
    fireEvent.change(signal, { target: { value: 'group:qa.out.task_submitted' } })
    expect(signal.value).toBe('group:qa.out.task_submitted')
    expect(wireFor(page, '정책 비교').dataset.verdict).toBe('open')
    expect(wireFor(page, '예외 조사').dataset.verdict).toBe('other')
    fireEvent.change(page.getByTestId('course-goal'), { target: { value: 'unread' } })
    expect(wireFor(page, '정책 비교').dataset.verdict).toBe('links-unread')
    expect(wireFor(page, '예외 조사').dataset.verdict).toBe('other')
  })

  it('keeps other completions but requires a prediction for the new lineage output and remembers it on return', () => {
    const key = 'dashboard:patchbay-course:v1:' + JSON.stringify([account.workspaceId, account.accountId])
    window.localStorage.setItem(key, JSON.stringify(['14', '83']))
    const page = mount()
    expect(page.getByTestId('course-start').getAttribute('href')).toBe('#' + patchbayCoursePath('01'))
    fireEvent.click(page.getByRole('button', { name: /업무별 실습/ }))
    fireEvent.change(page.getByTestId('recipe-search'), { target: { value: 'lineage_state' } })
    const job = () => page.getByRole('link', { name: /공식 지침과 오래된 기억 충돌/ })
    expect(job().dataset.solved).toBe('false')
    follow(job())
    fireEvent.click(page.getByRole('checkbox', { name: '지식 관리' }))
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    follow(page.getByRole('link', { name: '강좌 목록으로' }))
    expect(job().dataset.solved).toBe('true')
    cleanup()
    const reread = mount()
    expect(reread.getByTestId('course-start').getAttribute('href')).toBe('#' + patchbayCoursePath('01'))
    fireEvent.click(reread.getByRole('button', { name: /업무별 실습/ }))
    expect(reread.getByRole('link', { name: /공식 지침과 오래된 기억 충돌/ }).dataset.solved).toBe('true')
  })

  it('recovers from an invalid lesson and keeps the exercise usable if storage is blocked', () => {
    const access = vi.spyOn(window, 'localStorage', 'get').mockImplementation(() => { throw new Error('blocked') })
    const page = mount('bad-link')
    expect(page.getByRole('alert')).toBeTruthy()
    follow(page.getByRole('link', { name: /강좌 목록/ }))
    follow(page.getByTestId('course-start'))
    fireEvent.click(page.getByLabelText('다음 당직'))
    fireEvent.click(page.getAllByRole('radio')[1]!)
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    follow(page.getByRole('link', { name: '강좌 목록으로' }))
    expect((page.getByRole('progressbar') as HTMLProgressElement).value).toBe(1)
    expect(access).toHaveBeenCalled()
    access.mockRestore()
    page.unmount()
    const fresh = mount()
    expect((fresh.getByRole('progressbar') as HTMLProgressElement).value).toBe(0)
  })

  it('links proposed capabilities back to searchable, addressable practice and distinguishes external evidence', () => {
    const page = mount()
    fireEvent.click(page.getByRole('button', { name: /모듈 지도/ }))
    const modules = within(page.getByRole('region', { name: '모듈 지도' }))
    const total = () => Number(modules.getByRole('status').dataset.covered)
    const initial = total()
    // Every proposed module must be present for a case with several gaps.
    for (const input of modules.getAllByRole('checkbox')) fireEvent.click(input)
    expect(total()).toBe(recipes.length)
    expect(total()).toBeGreaterThan(initial)
    fireEvent.click(modules.getByRole('button', { name: '선택 초기화' }))
    expect(total()).toBe(initial)
    const planned = modules.getByLabelText('역할 분리 구현 가정')
    fireEvent.click(planned)
    fireEvent.click(planned.closest('.pc-part')!.querySelector('summary')!)
    fireEvent.click(modules.getByRole('button', { name: /역할 분리 관련 업무/ }))
    const module = page.getByLabelText('모듈 분야와 기능') as HTMLSelectElement
    expect(module.value).toBe('역할 분리')
    fireEvent.change(page.getByLabelText('참고 자료'), { target: { value: 'company' } })
    fireEvent.change(page.getByTestId('recipe-search'), { target: { value: '법무 계약' } })
    const link = page.getByRole('link', { name: /대형 계약 동시 검토/ })
    follow(link)
    expect(currentRoute.value.query.lesson).toBe('01')
    const guide = page.getByRole('link', { name: /GitLab/ })
    expect(new URL(guide.getAttribute('href')!).hostname).toBe('handbook.gitlab.com')
    follow(page.getByRole('link', { name: '강좌 목록으로' }))
    expect(document.activeElement).toBe(page.getByRole('link', { name: /대형 계약 동시 검토/ }))
    expect((page.getByLabelText('모듈 분야와 기능') as HTMLSelectElement).value).toBe('역할 분리')
    fireEvent.click(page.getByLabelText('확장 제안 없음'))
    expect(page.queryByRole('link', { name: /대형 계약 동시 검토/ })).toBeNull()
    fireEvent.click(page.getByRole('button', { name: /모듈 지도/ }))
    expect((page.getByLabelText('역할 분리 구현 가정') as HTMLInputElement).checked).toBe(true)
  })

  it('compares answer identity across reversed orders, keeps the citation with the original pair only and isolates the cable quiz', async () => {
    const fetch = vi.spyOn(globalThis, 'fetch')
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    const page = mount()
    const entry = () => page.getByRole('link', { name: /모델 심판 실습/ })
    follow(entry())
    const example = recipes.find(recipe => recipe.reference?.judgeOrder)
    if (!example?.reference?.judgeOrder) throw new Error('Missing judge comparison exercise')
    expect(currentRoute.value.query.lesson).toBe(example.id)
    const lab = within(page.getByRole('region', { name: '모델 심판 순서 실습' }))
    const result = () => lab.getByRole('status', { name: '판정 대조' }).dataset
    const first = within(lab.getByRole('group', { name: /^1차/ }))
    const second = within(lab.getByRole('group', { name: /^2차/ }))
    const pick = (round: typeof first, name: RegExp) => fireEvent.click(round.getByRole('button', { name }))
    const capture = async () => {
      await act(async () => { pick(lab, /판정 기록 복사/) })
      return copy.mock.calls.at(-1)![0]
    }
    const citation = lab.getByRole('link').getAttribute('href')!
    expect(first.getByRole('button', { name: /답 A/ }).getAttribute('aria-pressed')).toBe('true')
    expect(second.getByRole('button', { name: /답 B/ }).getAttribute('aria-pressed')).toBe('true')
    expect(result()).toMatchObject({ origin: 'paper', order: 'changed' })
    const record = await capture()
    expect(citation).toBe(example.reference.url)
    expect(record).toContain(citation)
    expect(record).toContain(example.id)
    const question = page.getByRole('checkbox', { name: /^평가 조정$/ }) as HTMLInputElement
    fireEvent.click(question)
    const next = lab.getByRole('combobox', { name: '다음 단계' }) as HTMLSelectElement
    const basis = lab.getByRole('combobox', { name: '두 평가의 비교 조건' })
    fireEvent.change(next, { target: { value: 'refer' } })
    fireEvent.change(basis, { target: { value: 'same' } })
    pick(second, /답 B/)
    expect(next.value).toBe('refer')
    expect(result().origin).toBe('paper')
    pick(second, /답 A/)
    expect(next.value).toBe('none')
    expect(result()).toMatchObject({ origin: 'input', order: 'consistent' })
    expect(await capture()).not.toContain(citation)
    pick(first, /답 B/)
    expect(result().order).toBe('changed')
    pick(second, /답 B/)
    expect(result().order).toBe('consistent')
    pick(first, /동점/)
    expect(result().order).toBe('split')
    pick(second, /동점/)
    expect(result().order).toBe('tie')
    pick(second, /판정 실패/)
    expect(result().order).toBe('failed')
    pick(lab, /비우고 직접 입력/)
    expect(result().order).toBe('hold')
    fireEvent.change(basis, { target: { value: 'same' } })
    pick(first, /답 A/)
    expect(result().order).toBe('empty')
    pick(second, /답 B/)
    expect(result()).toMatchObject({ origin: 'input', order: 'changed' })
    fireEvent.change(basis, { target: { value: 'different' } })
    expect(result().order).toBe('hold')
    pick(lab, /논문 예시 복원/)
    expect(result()).toMatchObject({ origin: 'paper', order: 'changed' })
    expect(question.checked).toBe(true)
    expect(page.container.querySelector('[data-passed]')).toBeNull()
    follow(page.getByRole('link', { name: '강좌 목록으로' }))
    expect(document.activeElement).toBe(entry())
    expect(window.localStorage.length).toBe(0)
    expect(fetch).not.toHaveBeenCalled()
  })

  it('compares the same module across jobs and keeps installation and integration visible after planning every extension', async () => {
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    const fetch = vi.spyOn(globalThis, 'fetch')
    const page = mount()
    const click = (name: RegExp) => fireEvent.click(page.getByRole('button', { name }))
    click(/모듈 지도/)
    click(/업무를 골라 비교/)
    for (const id of ['01', '47', '55', '64']) {
      fireEvent.change(page.getByTestId('recipe-search'), { target: { value: id } })
      fireEvent.click(page.getByRole('checkbox', { name: new RegExp('^' + id + ' .* 비교$') }))
    }
    click(/모듈 비교/)
    const tally = () => page.getByRole('status', { name: '선택 업무 집계' }).dataset
    const missing = (id: string) => page.container.querySelector<HTMLElement>(`[data-job="${id}"]`)?.dataset.missing
    expect(tally()).toMatchObject({ jobs: '4', pending: '3', covered: '2' })
    expect(missing('01')).toBe('3')
    expect(missing('47')).toBe('2')
    expect(missing('55')).toBe('0')
    expect(missing('64')).toBe('0')
    fireEvent.click(page.getByLabelText('역할 분리 구현 가정'))
    expect(missing('01')).toBe('2')
    expect(missing('47')).toBe('1')
    fireEvent.click(page.getByLabelText('결과 대조 구현 가정'))
    expect(tally()).toMatchObject({ pending: '1', covered: '3' })
    expect(missing('47')).toBe('0')
    fireEvent.click(page.getByLabelText('결재선 구현 가정'))
    expect(tally()).toMatchObject({ pending: '0', covered: '4' })
    expect(page.getByRole('region', { name: '선택 설치' })).toBeTruthy()
    expect(page.getByRole('region', { name: '외부 연동' })).toBeTruthy()
    expect(page.getByRole('region', { name: '별도 설정' })).toBeTruthy()
    follow(page.getByRole('link', { name: /이체 결과가 불명/ }))
    expect(currentRoute.value.query.lesson).toBe('47')
    follow(page.getByRole('link', { name: '강좌 목록으로' }))
    expect(document.activeElement).toBe(page.getByRole('link', { name: /이체 결과가 불명/ }))
    expect(tally()).toMatchObject({ pending: '0', covered: '4' })
    click(/^01 .* 선택 해제/)
    expect(page.queryByRole('region', { name: '선택 설치' })).toBeNull()
    expect(page.queryByLabelText('결재선 구현 가정')).toBeNull()
    expect(document.activeElement).toBe(page.getByRole('button', { name: /^47 .* 선택 해제/ }))
    await act(async () => { click(/비교 결과 복사/) })
    const copied = copy.mock.calls[0]![0]
    expect(copied).toContain(recipes.find(r => r.id === '47')!.title)
    expect(copied).not.toContain(recipes.find(r => r.id === '01')!.title)
    expect(copied).not.toContain('결재선')
    click(/선택 해제하고 전체/)
    expect((page.getByLabelText('결재선 구현 가정') as HTMLInputElement).checked).toBe(true)
    click(/추천 .*강/)
    expect((page.getByRole('progressbar') as HTMLProgressElement).value).toBe(0)
    expect(fetch).not.toHaveBeenCalled()
  })

  it('finds actual cables in the chosen exercises without counting a planned model call or changing a draft', () => {
    const fetch = vi.spyOn(globalThis, 'fetch')
    const page = mount()
    const click = (name: RegExp) => fireEvent.click(page.getByRole('button', { name }))
    click(/업무별 실습/)
    const selected = ['01', '55', '64']
    for (const id of selected) {
      fireEvent.change(page.getByTestId('recipe-search'), { target: { value: id } })
      fireEvent.click(page.getByRole('checkbox', { name: new RegExp('^' + id + ' .* 비교$') }))
    }
    click(/모듈 비교/)
    click(/기본 배선에 쓰인 기능 보기/)
    const inventory = within(page.getByRole('region', { name: '기본 배선 집계' }))
    const choose = (value: string) => fireEvent.change(inventory.getByRole('combobox'), { target: { value } })
    const links = () => inventory.queryAllByRole('link').map(a => a.getAttribute('href'))
    const path = (id: string) => '#' + patchbayCoursePath(id)
    // Count the physical cables in the documents, including the Switch inlet.
    const total = selected.reduce((sum, id) => {
      const task = activity(recipes.find(recipe => recipe.id === id)!)
      if (!task.ok) throw new Error(task.reason)
      const cables = parse(task.built.patch.toml).cables
      if (!Array.isArray(cables)) throw new Error('No serialized cables')
      return sum + cables.length
    }, 0)
    const counts = () => page.getByRole('region', { name: '기본 배선 집계' }).querySelector<HTMLElement>('[data-cables]')!.dataset
    expect(counts()).toMatchObject({ jobs: '3', cables: String(total) })
    expect(links()).toEqual([path('55')])
    choose('idle')
    expect(links()).toEqual([path('01')])
    choose('goal')
    expect(links()).toEqual([path('01'), path('55')])
    choose('CARRY')
    expect(links()).toEqual([])
    choose('NOW')
    expect(links()).toEqual(selected.map(path))
    choose('panel')
    expect(inventory.queryByRole('group', { name: '배선에 쓰인 업무' })).toBeNull()
    fireEvent.click(inventory.getByText(/업무 설계에 패널 심의 포함/))
    expect(links()).toEqual([path('64')])
    expect(inventory.getByRole('link').getAttribute('target')).toBe('_blank')
    choose('switch')
    click(/^55 .* 선택 해제/)
    expect(links()).toEqual([])
    expect(counts().jobs).toBe('2')
    click(/선택 해제하고 전체/)
    expect(links()).toContain(path('55'))
    expect(counts().jobs).toBe(String(recipes.length))
    expect(fetch).not.toHaveBeenCalled()
  })

  it('counts requests separately from both kinds of panel results, including a subscription to all results', () => {
    const [ask, answer, missing, both] = recipes.slice(0, 4)
    if (!ask || !answer || !missing || !both) throw new Error('Need four distinct exercises')
    const routes = new Map([
      [ask, newCable([], 'board:updates.out.post_published', 'panel:checks.in.deliberate')],
      [answer, newCable([], 'panel:checks.out.settled', 'keeper:reviewer.in.inbox')],
      [missing, newCable([], 'panel:checks.out.degraded', 'keeper:auditor.in.inbox')],
      [both, newCable([], 'panel:checks.out.all', 'keeper:observer.in.inbox')],
    ])
    const { patch } = panelTemplate('incoming', [{ preset: 'checks', output: 'compare', connected: true }])
    vi.spyOn(activities, 'activity').mockImplementation(recipe => {
      const task = activity(recipe)
      if (!task.ok) return task
      const cable = routes.get(recipe)
      const cables = cable ? [cable] : [newCable([], 'domain:verifier.out.all', 'keeper:reviewer.in.inbox')]
      return { ...task, built: { ...task.built, patch: { ...patch, cables } } }
    })
    const page = mount()
    fireEvent.click(page.getByRole('button', { name: /모듈 지도/ }))
    fireEvent.click(page.getByRole('button', { name: /기본 배선에 쓰인 기능 보기/ }))
    const inventory = within(page.getByRole('region', { name: '기본 배선 집계' }))
    const linked = (value: string) => {
      fireEvent.change(inventory.getByRole('combobox'), { target: { value } })
      return within(inventory.getByRole('group', { name: '배선에 쓰인 업무' }))
        .getAllByRole('link').map(a => a.getAttribute('href'))
    }
    const path = (id: string) => '#' + patchbayCoursePath(id)
    expect(linked('panel')).toEqual([path(ask.id)])
    expect(linked('panelSettled')).toEqual([path(answer.id), path(both.id)])
    expect(linked('panelDegraded')).toEqual([path(missing.id), path(both.id)])
  })

  it('excludes unreadable gate conditions and withholds the feature picker when no selected patch can be read', () => {
    const page = mount()
    const click = (name: RegExp) => fireEvent.click(page.getByRole('button', { name }))
    click(/업무별 실습/)
    for (const id of ['01', '55']) {
      fireEvent.change(page.getByTestId('recipe-search'), { target: { value: id } })
      fireEvent.click(page.getByRole('checkbox', { name: new RegExp('^' + id + ' .* 비교$') }))
    }
    click(/모듈 비교/)
    const broken = vi.spyOn(activities, 'activity').mockImplementation(recipe => {
      const task = activity(recipe)
      if (!task.ok || recipe.id !== '01') return task
      const patch = task.built.patch
      const cables = patch.cables.map(cable => ({ ...cable, gate: 'not(' }))
      return { ...task, built: { ...task.built, patch: { ...patch, cables } } }
    })
    click(/기본 배선에 쓰인 기능 보기/)
    const inventory = within(page.getByRole('region', { name: '기본 배선 집계' }))
    expect(inventory.getByRole('alert').textContent).toContain('01')
    expect(inventory.getByRole('link').getAttribute('href')).toBe('#' + patchbayCoursePath('55'))
    click(/^55 .* 선택 해제/)
    expect(inventory.getByRole('alert').textContent).toContain('01')
    expect(inventory.queryByRole('combobox')).toBeNull()
    broken.mockRestore()
    click(/기본 배선에 쓰인 기능 접기/)
    click(/기본 배선에 쓰인 기능 보기/)
    const restored = within(page.getByRole('region', { name: '기본 배선 집계' }))
    expect(restored.queryByRole('alert')).toBeNull()
    fireEvent.change(restored.getByRole('combobox'), { target: { value: 'idle' } })
    expect(restored.getByRole('link').getAttribute('href')).toBe('#' + patchbayCoursePath('01'))
  })

  it('selects or releases only the matching jobs, including a partial selection, and never loses a hidden job', () => {
    const page = mount()
    const click = (name: RegExp) => fireEvent.click(page.getByRole('button', { name }))
    click(/업무별 실습/)
    const all = () => page.getByRole('checkbox', { name: '검색 결과 전체 선택' }) as HTMLInputElement
    const search = (value: string) => fireEvent.change(page.getByTestId('recipe-search'), { target: { value } })
    search('47 이체')
    fireEvent.click(all())
    search('')
    fireEvent.change(page.getByLabelText('참고 자료'), { target: { value: 'research' } })
    fireEvent.click(page.getByRole('checkbox', { name: /^64 .* 비교$/ }))
    expect(all().indeterminate).toBe(true)
    fireEvent.click(all())
    expect(all().checked).toBe(true)
    fireEvent.click(all())
    expect(all().checked).toBe(false)
    search('no-matching-job')
    expect(all().disabled).toBe(true)
    click(/모듈 비교/)
    expect(page.getByRole('status', { name: '선택 업무 집계' }).dataset).toMatchObject({ jobs: '1', pending: '2' })
    click(/^47 .* 선택 해제/)
    expect(page.queryByRole('list', { name: '선택한 업무' })).toBeNull()
    click(/업무별 실습/)
    search('64')
    fireEvent.click(all())
    search('no-matching-job')
    const clear = page.getByRole('button', { name: '업무 선택 해제' })
    clear.focus()
    fireEvent.click(clear)
    expect(document.activeElement).toBe(page.getByTestId('recipe-search'))
    expect((page.getByRole('button', { name: /모듈 비교/ }) as HTMLButtonElement).disabled).toBe(true)
  })

  it('binds the alternate to its own wire after renumbering, reordering and retargeting the exercise', () => {
    const source = recipes.find(recipe => recipe.practice?.roster === 'busy')
    if (!source) throw new Error('Missing busy roster')
    const example: Recipe = { ...source, id: 'transfer', wires: [
      ['submit', '확인', { kind: 'group', id: 'legal' }],
      ['submit', '지급', { kind: 'group', id: 'finance', whenBusy: { kind: 'keeper', name: 'coordinator' } }],
    ] }
    const exercise = activity(example)
    if (!exercise.ok) throw new Error(exercise.reason)
    const open = (targets: string[]) => new Set(exercise.rows.filter(row => targets.includes(row.cable.toJack))
      .map(row => row.cable.id))
    const legal = inJack('group:legal', 'dispatch_one')
    const finance = inJack('group:finance', 'dispatch_one')
    const alternate = inJack('keeper:coordinator', 'inbox')
    expect(grade(exercise, open([legal, alternate]), false, null).passed).toBe(true)
    expect(grade(exercise, open([legal, finance]), false, null).passed).toBe(false)
    for (const practice of [{ roster: 'unknown' }, { eventGoal: 'unlinked' }] as const) {
      const task = activity({ ...example, practice })
      if (!task.ok) throw new Error(task.reason)
      const destinations = task.rows.filter(row => row.state === 'open').map(row => row.cable.toJack)
      expect(destinations).toEqual('roster' in practice ? [legal] : [])
    }
    const missing = activity({ ...example, wires: [['submit', '검토', { kind: 'group', id: 'absent' }]] })
    expect(missing).toMatchObject({ ok: false, field: 'to-0' })
  })

  it('builds a disabled exercise for every address and grades every recipient independently of the Switch input', () => {
    const areas = new Set<string>()
    for (const recipe of recipes) {
      const task = activity(recipe)
      if (!task.ok) throw new Error(recipe.id + ' ' + task.reason)
      expect(task.built.patch.enabled).toBe(false)
      if (task.lesson) areas.add(recipe.area)
      const expected = task.goal || !task.linked ? recipe.wires.flatMap(([signal, role, receiver]) => {
        if (signal !== task.signal && !(signal === 'reject' && task.signal === 'stalled')) return []
        if (receiver?.kind !== 'group' || !receiver.whenBusy) return [role]
        if (task.availability === 'unknown') return []
        return [task.availability === 'busy' ? role + ' · 대체' : role]
      }) : []
      const picks = new Set(task.rows.filter(row => expected.includes(row.role)).map(row => row.cable.id))
      expect(picks.size, recipe.id).toBe(expected.length)
      expect(grade(task, picks, !picks.size, task.lesson?.answer ?? null).passed, recipe.id).toBe(true)
      expect(grade(task, new Set(), false, task.lesson?.answer ?? null).passed, recipe.id).toBe(false)
    }
    expect(areas).toEqual(new Set(recipes.map(recipe => recipe.area)))
    expect(areas.size).toBe(lessons.length)
  })

  it('keeps the visual diagram spoiler-free before submit, syncs wire toggles with checkboxes, and clears verdicts on retry', () => {
    const fetch = vi.spyOn(globalThis, 'fetch')
    const task14 = activity(recipes.find(r => r.id === '14')!)
    if (!task14.ok) throw new Error(task14.reason)
    const [openRow, otherRow] = task14.rows
    const page = mount('14')
    const diagram = within(page.getByTestId('course-diagram'))

    // Pre-submit: zero revealed verdicts anywhere in the diagram.
    expect(page.getByTestId('course-diagram').querySelectorAll('[data-verdict]')).toHaveLength(0)

    const wire0 = diagram.getByTestId(`course-wire-${openRow!.cable.id}`)
    const wire1 = diagram.getByTestId(`course-wire-${otherRow!.cable.id}`)
    const box0 = page.getByLabelText('다음 당직') as HTMLInputElement
    const box1 = page.getByLabelText('당직 책임') as HTMLInputElement

    // Bidirectional sync: diagram wire button -> checkbox, checkbox -> diagram wire button.
    fireEvent.click(wire0)
    expect(box0.checked).toBe(true)
    expect(wire0.getAttribute('aria-pressed')).toBe('true')
    expect(wire0.getAttribute('aria-label')).not.toContain('선택함')
    fireEvent.click(box1)
    expect(wire1.getAttribute('aria-pressed')).toBe('true')

    // "열리는 경로 없음" clears all diagram wire selections.
    fireEvent.click(page.getByLabelText('열리는 경로 없음'))
    expect(wire0.getAttribute('aria-pressed')).toBe('false')
    expect(wire1.getAttribute('aria-pressed')).toBe('false')

    // Wrong pick + submit reveals honest verdicts per wire.
    fireEvent.click(wire1)
    fireEvent.click(page.getAllByRole('radio')[1]!)
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    expect(page.getByRole('status').dataset.passed).toBe('false')
    expect(wire0.dataset.verdict).toBe('open')
    expect(wire1.dataset.verdict).toBe('other')

    // Retrying via the diagram clears revealed verdicts immediately.
    fireEvent.click(wire1)
    expect(page.queryByRole('status')).toBeNull()
    expect(page.getByTestId('course-diagram').querySelectorAll('[data-verdict]')).toHaveLength(0)
    expect(box1.checked).toBe(false)
    expect(fetch).not.toHaveBeenCalled()
  })

  it('shows effective busy Group rosters on 01, 2-hop Switch branches on 55, and goal mismatch on 82 without spoiling', () => {
    const task01 = activity(recipes.find(r => r.id === '01')!)
    const task55 = activity(recipes.find(r => r.id === '55')!)
    const task82 = activity(recipes.find(r => r.id === '82')!)
    if (!task01.ok || !task55.ok || !task82.ok) throw new Error('Lesson failed to build')

    // Lesson 01: Group targets show effective BUSY roster before submit, zero verdicts until checked.
    const page = mount('01')
    const legal = page.getByTestId('course-target-group:legal')
    const legalStatuses = Array.from(legal.querySelectorAll<HTMLElement>('[data-member]'), el => el.dataset.status)
    expect(legalStatuses).toEqual(['busy', 'busy'])
    expect(page.getByTestId('course-diagram').querySelectorAll('[data-verdict]')).toHaveLength(0)
    fireEvent.click(page.getByLabelText('법무 검토 · 대체'))
    fireEvent.click(page.getByLabelText('재무 검토'))
    fireEvent.click(page.getAllByRole('radio')[0]!)
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    const verdictOf = (rows: typeof task01.rows, role: string) => {
      const row = rows.find(r => r.role === role)!
      return page.getByTestId(`course-wire-${row.cable.id}`).dataset.verdict
    }
    expect(verdictOf(task01.rows, '법무 검토')).toBe('closed')
    expect(verdictOf(task01.rows, '법무 검토 · 대체')).toBe('open')
    expect(verdictOf(task01.rows, '재무 검토')).toBe('open')
    expect(verdictOf(task01.rows, '계약 책임')).toBe('other')

    // Lesson 55: 2-hop Switch card stays neutral before submit, then opens input + stalled & reject arm.
    act(() => { navigate(patchbayCoursePath('55')) })
    const switchCard = page.getByTestId('course-diagram-switch')
    expect(switchCard.dataset.verdict).toBeUndefined()
    expect(page.getByTestId('course-diagram').querySelectorAll('[data-verdict]')).toHaveLength(0)
    fireEvent.click(page.getByLabelText('기술 책임'))
    fireEvent.click(page.getByLabelText('수정 조정'))
    fireEvent.click(page.getAllByRole('radio')[0]!)
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    expect(page.getByTestId('course-diagram-switch').dataset.verdict).toBe('open')
    expect(verdictOf(task55.rows, '기술 책임')).toBe('open')
    expect(verdictOf(task55.rows, '수정 조정')).toBe('open')
    expect(verdictOf(task55.rows, '통합 담당')).toBe('other')
    expect(verdictOf(task55.rows, '동료 검토')).toBe('other')

    // Lesson 82: missing goal keeps diagram neutral before submit, then marks matching signal as outside.
    act(() => { navigate(patchbayCoursePath('82')) })
    expect(page.getByTestId('course-diagram').querySelectorAll('[data-verdict]')).toHaveLength(0)
    fireEvent.click(page.getByLabelText('열리는 경로 없음'))
    fireEvent.click(page.getAllByRole('radio')[1]!)
    fireEvent.click(page.getByRole('button', { name: '정답과 해설 확인' }))
    expect(verdictOf(task82.rows, '지식 정리')).toBe('outside')
    expect(verdictOf(task82.rows, '후임 지원')).toBe('other')
  })

  it('builds a connected visual diagram model for every recipe (01-99) with every wire anchored at both ends', () => {
    for (const recipe of recipes) {
      const task = activity(recipe)
      if (!task.ok) throw new Error(recipe.id + ' ' + task.reason)
      const diagram = buildLessonDiagram(task, ports)
      expect(diagram.sources.length, recipe.id).toBeGreaterThan(0)
      expect(diagram.targets.length, recipe.id).toBeGreaterThan(0)
      expect(diagram.wires.length, recipe.id).toBe(task.rows.length)
      const sourceJacks = new Set(diagram.sources.flatMap(card => card.sockets.map(s => s.jack)))
      const targetKeys = new Set(diagram.targets.map(card => card.key))
      for (const wire of diagram.wires) {
        expect(sourceJacks.has(wire.sourceJack), `${recipe.id} source ${wire.sourceJack}`).toBe(true)
        expect(targetKeys.has(wire.targetKey), `${recipe.id} target ${wire.targetKey}`).toBe(true)
      }
      if (task.built.verdictSplit) {
        expect(diagram.switchNode, recipe.id).not.toBeNull()
        expect(diagram.switchNode!.branches.length, recipe.id).toBeGreaterThan(0)
      } else {
        expect(diagram.switchNode, recipe.id).toBeNull()
      }
      expect(diagram.directWires.length + (diagram.switchNode?.branches.length ?? 0), recipe.id).toBe(diagram.wires.length)
    }
  })
})
