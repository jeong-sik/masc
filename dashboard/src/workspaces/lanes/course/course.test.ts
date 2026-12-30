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
import { activity, grade, ports } from './activity'
import { buildLessonDiagram } from './diagram-model'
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
