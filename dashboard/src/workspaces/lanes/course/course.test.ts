import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { parse } from 'smol-toml'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../../core/auth'
import { inJack } from '../../../lib/patchbay-address'
import { forgetUnsavedPatch, keepUnsavedPatch, unsavedPatch } from '../../../patchbay/patchbay-drafts'
import { createEmptyPatch } from '../../../patchbay/patchbay-model'
import { patchbayCoursePath, patchbayPracticePath } from '../../../routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../../../routes/router'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { routed } from '../../../test-support/routed-screen'
import { workspaceEntry } from '../../registry'
import { recipes } from '../recipes/catalog'
import { activity, grade } from './activity'
import { PatchbayCourse } from './index'
import { lessons } from './syllabus'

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
    const effects = () => Array.from(page.getByTestId('recipe-conditions').querySelectorAll<HTMLElement>('[data-effect]'),
      el => el.dataset.effect)
    expect(effects()).toEqual(['closed', 'outside', 'open', 'outside', 'open', 'outside'])
    fireEvent.change(page.getByTestId('recipe-trial-idle'), { target: { value: 'unknown' } })
    expect(effects()).toEqual(['dynamic', 'outside', 'dynamic', 'outside', 'open', 'outside'])
    fireEvent.change(page.getByTestId('recipe-trial-goal'), { target: { value: '' } })
    expect(effects()).toEqual(['outside', 'outside', 'outside'])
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
    fireEvent.change(page.getByTestId('recipe-trial-goal'), { target: { value: 'rollout' } })
    expect(page.getByTestId('recipe-conditions').querySelector('[data-effect="open"]')).not.toBeNull()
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

  it('builds a disabled exercise for every address and grades every recipient independently of the Switch input', () => {
    const areas = new Set<string>()
    for (const recipe of recipes) {
      const task = activity(recipe)
      if (!task.ok) throw new Error(recipe.id + ' ' + task.reason)
      expect(task.built.patch.enabled).toBe(false)
      if (task.lesson) areas.add(recipe.area)
      const expected = task.goal || !task.linked ? recipe.wires.flatMap(([signal, role]) => {
        if (signal !== task.signal && !(signal === 'reject' && task.signal === 'stalled')) return []
        return [role === '법무 검토' && recipe.id === '01' ? role + ' · 대체' : role]
      }) : []
      const picks = new Set(task.rows.filter(row => expected.includes(row.role)).map(row => row.cable.id))
      expect(picks.size, recipe.id).toBe(expected.length)
      expect(grade(task, picks, !picks.size, task.lesson?.answer ?? null).passed, recipe.id).toBe(true)
      expect(grade(task, new Set(), false, task.lesson?.answer ?? null).passed, recipe.id).toBe(false)
    }
    expect(areas).toEqual(new Set(recipes.map(recipe => recipe.area)))
    expect(areas.size).toBe(lessons.length)
  })
})
