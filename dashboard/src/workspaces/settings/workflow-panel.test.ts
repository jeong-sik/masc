// @vitest-environment jsdom
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { WorkflowPanel } from './workflow-panel'

const toml = 'version = 1\n[[schedules]]\nid = "a.m."\nkeeper = "reports"\ndelivery = "queue"\n'
const revised = toml.replace('"queue"', '"patchbay"')
const a = { id: 'a.m.', keeper: 'reports', recurrence: { kind: 'daily', hour: 8, minute: 30, second: 0, timezone: 'Asia/Seoul' }, urgency: 'normal', has_reply: true, delivery: 'queue' }
const b = { id: 'noon', keeper: 'news', recurrence: { kind: 'interval', interval_sec: 900 }, urgency: null, has_reply: false, delivery: 'queue' }
const wired = { ...b, id: 'evening', delivery: 'patchbay' }
const exported = { ok: true, toml, schedules: [a, b, wired], omitted: 1, lock_warnings: [] }
const patch = { item: 'patches', name: 'morning.toml', seen: null }
const wake = { item: 'schedules', name: 'a.m.', seen: 'b'.repeat(64) }
const notes = { notes: [], changes: [] }
const preview = {
  ok: true,
  patches: [{ name: patch.name, enabled: true, operator_authority: true, cables: 1 }],
  rows: [
    { ...patch, ...notes, save_group: 'patches', standing: { kind: 'add' } },
    { ...wake, ...notes, save_group: 'patchbay_wakes', standing: { kind: 'change', diff: 'reports\n- queue\n+ patchbay' } },
    { ...wake, ...notes, save_group: 'patchbay_wakes', name: 'noon', standing: { kind: 'same' } },
    { ...wake, ...notes, save_group: 'patchbay_wakes', name: 'missing', standing: { kind: 'refused', reason: '수신자 확인 필요' } },
  ],
}
const response = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })

describe('워크플로 TOML', () => {
  let container: HTMLDivElement
  let requests: { path: string; body: unknown }[]
  let answers: Record<string, () => Response | Promise<Response>>
  const ui = () => within(container)
  const editor = () => ui().getByTestId('workflow-text') as HTMLTextAreaElement
  const button = (name: string) => ui().getByTestId('workflow-' + name) as HTMLButtonElement
  const press = (name: string) => fireEvent.click(button(name))
  const input = (text: string) => fireEvent.input(editor(), { target: { value: text } })

  beforeEach(() => {
    resetAuthStateForTests()
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ role: 'admin' })
    container = document.body.appendChild(document.createElement('div'))
    requests = []
    answers = {
      export: () => response(exported),
      draft: () => response({ ok: true, toml: revised }),
      preview: () => response(preview),
      apply: () => response({ ok: true, rows: [
        { ...patch, outcome: { kind: 'written' } },
        { ...wake, outcome: { kind: 'conflict' } },
      ] }),
    }
    vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const path = String(url).replace('/api/v1/settings/workflow/', '')
      requests.push({ path, body: JSON.parse(String(init?.body)) })
      return answers[path]?.() ?? new Response(null, { status: 404 })
    }))
    render(html`<${WorkflowPanel} />`, { container })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.unstubAllGlobals()
  })

  it('loads just the checked stores and makes a new comparison mandatory after every edit', async () => {
    fireEvent.click(ui().getByRole('checkbox', { name: '패치' }))
    press('load')
    await waitFor(() => expect(editor().value).toBe(toml))
    expect(requests).toEqual([{ path: 'export', body: { items: ['schedules'] } }])
    expect(container.textContent).toContain('개인 소유 항목 1개')
    input(revised)
    press('compare')
    await ui().findByTestId('workflow-all')
    expect(button('apply').disabled).toBe(true)
    expect(ui().queryByText('noon')).toBeNull()
    fireEvent.click(ui().getByRole('checkbox', { name: /그대로인 항목/ }))
    expect(ui().getByText('noon')).toBeTruthy()
    expect(ui().getByText('수신자 확인 필요')).toBeTruthy()
    expect(ui().getByText('저장 후 켜짐 · 연결 1개')).toBeTruthy()
    fireEvent.click(ui().getByRole('checkbox', { name: /a\.m\./ }))
    expect(button('apply').disabled).toBe(false)
    const order = () => ui().getByTestId('workflow-order').textContent
    expect(order()).toContain('패치베이 예약 1개')
    expect(order()).not.toContain('패치 1개')
    expect(container.querySelector('.wf-dock')?.textContent).not.toContain('운영자 권한')
    fireEvent.click(ui().getByRole('checkbox', { name: /morning\.toml/ }))
    expect(order()).toContain('패치 1개 → 패치베이 예약 1개')
    expect(container.querySelector('.wf-dock')?.textContent).toContain('운영자 권한 1개')
    input(revised + '# changed')
    expect(ui().queryByTestId('workflow-apply')).toBeNull()
    expect(ui().queryByTestId('workflow-all')).toBeNull()
    press('load')
    fireEvent.click(await ui().findByText('계속 편집'))
    expect(editor().value).toBe(revised + '# changed')
    expect(requests.map(r => r.path)).toEqual(['export', 'preview', 'export'])
  })

  it('reviews only the Add-on model tables and displays the walk before selection', async () => {
    const models = { item: 'runtime', name: 'runtime.addon_exact_lanes', seen: 'c'.repeat(64) }
    const table = 'version = 1\n[runtime.addon_exact_lanes.quiz.grade]\nenabled = false\n'
    const release = 'version = 1\n[[patchbay_outputs]]\ninstallation_id = "quiz"\noutput = "grade"\nrun_id = "world"\n'
    const change = { kind: 'change', diff: 'quiz/grade → judging / grader\n- enabled = false' }
    answers.export = () => response({ ...exported, toml: table, schedules: [] })
    answers.preview = () => response({ ok: true, patches: [], rows: [{ ...models, ...notes, save_group: 'runtime', standing: change }] })
    answers.apply = () => response({ ok: true, rows: [{ ...models, outcome: { kind: 'written' } }] })
    for (const name of ['패치', /반복 예약의 전달 방식/, 'Add-on 출력별 모델 배정']) {
      fireEvent.click(ui().getByRole('checkbox', { name }))
    }
    press('load')
    await waitFor(() => expect(editor().value).toBe(table))
    expect(requests[0]).toEqual({ path: 'export', body: { items: ['runtime'] } })
    input(release)
    press('compare')
    await ui().findByTestId('workflow-all')
    expect(container.querySelector('[data-item="runtime"] summary')?.textContent).toContain('Add-on 출력별 모델 배정')
    expect(container.querySelector('[data-item="runtime"] pre')?.textContent).toContain('judging / grader')
    expect(button('apply').disabled).toBe(true)
    fireEvent.click(ui().getByRole('checkbox', { name: /runtime\.addon_exact_lanes/ }))
    press('apply')
    await ui().findByTestId('workflow-result')
    expect(requests.at(-1)).toEqual({ path: 'apply', body: { toml: release, selected: [models] } })
  })

  it('requires an explicit host, keeps edited instructions and requests only the chosen output draft', async () => {
    const selected = { installation_id: 'lesson.v2', output: 'grade', run_id: 'desk', enabled: false }
    const source = 'version = 1\n[[patchbay_outputs]]\ninstallation_id = "lesson.v2"\noutput = "grade"\nrun_id = "desk"\n'
    answers['output-options'] = () => response({ ok: true, unreadable: 2, keepers: ['examiner', 'assistant'], outputs: [
      { ...selected, output: 'author', enabled: true }, selected,
    ] })
    answers['output-draft'] = () => response({ ok: true, toml: source })
    input('version = 1\n# keep')
    press('output')
    const panel = within(await ui().findByTestId('workflow-output-form'))
    expect(ui().queryByTestId('workflow-compare')).toBeNull()
    expect(ui().queryByTestId('workflow-apply')).toBeNull()
    expect(panel.getByText(/소유자를 확인할 수 없는 출력 2개/)).toBeTruthy()
    expect(panel.getAllByRole('radio')).toHaveLength(2)
    expect(panel.getAllByRole('radio').every(r => !(r as HTMLInputElement).checked)).toBe(true)
    fireEvent.click(panel.getByRole('radio', { name: /grade/ }))
    expect(panel.getByText(/지금은 꺼진 출력/)).toBeTruthy()
    fireEvent.input(panel.getByLabelText('새 패치 ID'), { target: { value: 'check-answer' } })
    const instructions = '채점 기준과 비교하세요.\n정답을 인용하세요.'
    fireEvent.input(panel.getByLabelText('실행 지시'), { target: { value: instructions } })
    expect(button('generate-output').disabled).toBe(true)
    fireEvent.change(panel.getByLabelText('실행 담당 Keeper'), { target: { value: 'assistant' } })
    expect(panel.getByRole('status').textContent).toContain('lesson.v2 · grade → assistant')
    press('generate-output')
    await ui().findByText('계속 편집')
    expect(editor().value).toBe('version = 1\n# keep')
    fireEvent.click(ui().getByText('새 내용으로 교체'))
    expect(editor().value).toBe(source)
    expect(ui().queryByTestId('workflow-apply')).toBeNull()
    expect(requests).toEqual([
      { path: 'output-options', body: {} },
      { path: 'output-draft', body: { ...selected, patch: 'check-answer', keeper: 'assistant', instructions } },
    ])
  })

  it('keeps the draft on a refused request, lets the operator resume it, and restores the earlier file on close', async () => {
    input('version = 1\n# existing document')
    press('compose')
    const panel = within(await ui().findByTestId('workflow-composer'))
    expect(ui().queryByTestId('workflow-compare')).toBeNull()
    expect(ui().queryByTestId('workflow-apply')).toBeNull()
    fireEvent.click(panel.getByRole('checkbox', { name: /a\.m\./ }))
    fireEvent.input(panel.getByLabelText('새 패치 ID'), { target: { value: 'brief' } })
    answers.draft = () => new Response(null, { status: 409 })
    press('generate')
    await panel.findByRole('alert')
    expect(button('generate').disabled).toBe(false)
    expect((panel.getByLabelText('새 패치 ID') as HTMLInputElement).value).toBe('brief')
    answers.draft = () => response({ ok: true, toml: revised })
    press('generate')
    fireEvent.click(await ui().findByText('계속 편집'))
    expect((panel.getByRole('checkbox', { name: /a\.m\./ }) as HTMLInputElement).checked).toBe(true)
    fireEvent.click(panel.getByRole('button', { name: '닫기' }))
    await waitFor(() => expect(document.activeElement).toBe(button('compose')))
    expect(editor().value).toBe('version = 1\n# existing document')
    expect(button('compare').disabled).toBe(false)
    expect(requests.map(r => r.path)).toEqual(['export', 'draft', 'draft'])
  })

  it('labels a conflicting table from the package policy and sends what the operator saw', async () => {
    const blocked = { installation_id: 'broadcast', output: 'review', run_id: 'live', enabled: false, patch_only: true }
    const other = { ...blocked, installation_id: 'editor', patch_only: false }
    answers['output-options'] = () => response({ ok: true, keepers: ['director'], outputs: [blocked, other] })
    answers['output-draft'] = () => response({ ok: true, toml: revised })
    press('output')
    const panel = within(await ui().findByTestId('workflow-output-form'))
    fireEvent.click(panel.getByRole('radio', { name: /editor.*현재 꺼짐/ }))
    expect(panel.getByText(/지금은 꺼진 출력/)).toBeTruthy()
    fireEvent.click(panel.getByRole('radio', { name: /broadcast.*패치 전용/ }))
    expect(panel.queryByText(/지금은 꺼진 출력/)).toBeNull()
    expect(panel.getByText(/모델 표가 요청을 막고 있습니다/)).toBeTruthy()
    fireEvent.change(panel.getByLabelText('실행 담당 Keeper'), { target: { value: 'director' } })
    fireEvent.input(panel.getByLabelText('새 패치 ID'), { target: { value: 'check-script' } })
    fireEvent.input(panel.getByLabelText('실행 지시'), { target: { value: '원고 검토' } })
    press('generate-output')
    await waitFor(() => expect(editor().value).toBe(revised))
    expect(requests.at(-1)).toEqual({ path: 'output-draft', body: {
      ...blocked, patch: 'check-script', keeper: 'director', instructions: '원고 검토',
    } })
  })

  it('does not let a duplicate model name choose between different runs', async () => {
    const item = { installation_id: 'quiz', output: 'grade', run_id: 'desk', enabled: true }
    answers['output-options'] = () => response({ ok: true, keepers: ['judge'], outputs: [
      item, { ...item, run_id: 'other' },
    ] })
    press('output')
    await ui().findByRole('alert')
    expect(ui().queryByTestId('workflow-output-form')).toBeNull()
    expect(requests.map(r => r.path)).toEqual(['output-options'])
  })

  it('rejects a full runtime document offered as a workflow change', async () => {
    answers.preview = () => response({ ok: true, patches: [], rows: [
      { ...notes, item: 'runtime', save_group: 'runtime', name: 'runtime.toml', seen: 'a'.repeat(64), standing: { kind: 'change', diff: 'unexpected' } },
    ] })
    input(revised)
    press('compare')
    await ui().findByRole('alert')
    expect(ui().queryByTestId('workflow-apply')).toBeNull()
    expect(ui().queryByTestId('workflow-all')).toBeNull()
  })

  it('composes from the actual targets and blocks carrying an original reply, even after filtering', async () => {
    press('compose')
    const panel = within(await ui().findByTestId('workflow-composer'))
    expect(panel.queryByText(/evening/)).toBeNull()
    expect(panel.getByRole('checkbox', { name: /a\.m\./ }).parentElement?.textContent).toContain('08:30')
    fireEvent.input(panel.getByRole('textbox'), { target: { value: 'morning' } })
    fireEvent.change(panel.getByRole('combobox'), { target: { value: 'carry' } })
    fireEvent.click(panel.getByRole('checkbox', { name: /a\.m\./ }))
    const search = panel.getByRole('searchbox')
    fireEvent.input(search, { target: { value: 'news' } })
    fireEvent.click(panel.getByRole('checkbox', { name: /보이는 1개/ }))
    expect(panel.getByRole('status').textContent).toContain('검색 밖 1개')
    expect(button('generate').disabled).toBe(true)
    fireEvent.change(panel.getByRole('combobox'), { target: { value: 'at_tick' } })
    press('generate')
    await waitFor(() => expect(editor().value).toBe(revised))
    expect(requests).toEqual([
      { path: 'export', body: { items: ['schedules'] } },
      { path: 'draft', body: { patch: 'morning', wake: 'at_tick', schedules: [
        { id: a.id, keeper: a.keeper }, { id: b.id, keeper: b.keeper },
      ] } },
    ])
    expect(ui().queryByTestId('workflow-apply')).toBeNull()
  })

  it('sends only chosen changes with the original comparison and never retries a conflict by itself', async () => {
    input(revised)
    press('compare')
    fireEvent.click(await ui().findByTestId('workflow-all'))
    press('apply')
    await ui().findByTestId('workflow-result')
    expect(requests).toEqual([
      { path: 'preview', body: { toml: revised } },
      { path: 'apply', body: { toml: revised, selected: [patch, wake] } },
    ])
    expect(container.querySelector('[data-outcome="written"]')).toBeTruthy()
    expect(container.querySelector('[data-outcome="conflict"]')).toBeTruthy()
    expect(container.querySelector('.wf-dock')?.textContent).toContain('확인 필요 1개')
    expect(ui().queryByTestId('workflow-apply')).toBeNull()
    press('compare')
    await ui().findByTestId('workflow-all')
    expect(button('apply').disabled).toBe(true)
    expect(requests.map(r => r.path)).toEqual(['preview', 'apply', 'preview'])
  })

  it('does not call a missing or repeated receipt a confirmed save', async () => {
    const row = { ...wake, outcome: { kind: 'written' } }
    for (const rows of [[], [row, row], [{ ...row, name: 'other' }]]) {
      answers.apply = () => response({ ok: true, rows })
      input(revised)
      press('compare')
      await ui().findByTestId('workflow-all')
      fireEvent.click(ui().getByRole('checkbox', { name: /a\.m\./ }))
      press('apply')
      await ui().findByText(/다시 비교하세요/)
      expect(ui().queryByTestId('workflow-result')).toBeNull()
      expect(ui().queryByTestId('workflow-apply')).toBeNull()
      expect(requests.at(-1)?.body).toEqual({ toml: revised, selected: [wake] })
    }
  })

  it('holds a local edit across navigation and drops it together with a late read on account change', async () => {
    input(revised)
    const remount = () => {
      render(null, { container })
      render(html`<${WorkflowPanel} />`, { container })
    }
    remount()
    expect(editor().value).toBe(revised)
    let release!: (response: Response) => void
    answers.export = () => new Promise(resolve => { release = resolve })
    press('load')
    await waitFor(() => expect(release).toBeTypeOf('function'))
    render(null, { container })
    bumpSessionEpoch()
    render(html`<${WorkflowPanel} />`, { container })
    await act(async () => release(response(exported)))
    expect(editor().value).toBe('')
    expect(button('compare').disabled).toBe(true)
  })
})
