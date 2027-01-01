// @vitest-environment jsdom
import { act, fireEvent, render, within } from '@testing-library/react'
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
  patches: [{ name: patch.name, enabled: true, cables: 1 }],
  rows: [
    { ...patch, ...notes, standing: { kind: 'add' } },
    { ...wake, ...notes, standing: { kind: 'change', diff: 'reports\n- queue\n+ patchbay' } },
    { ...wake, ...notes, name: 'noon', standing: { kind: 'same' } },
    { ...wake, ...notes, name: 'missing', standing: { kind: 'refused', reason: '수신자 확인 필요' } },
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
    await vi.waitFor(() => expect(editor().value).toBe(toml))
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
    input(revised + '# changed')
    expect(button('apply').disabled).toBe(true)
    expect(ui().queryByTestId('workflow-all')).toBeNull()
    press('load')
    fireEvent.click(await ui().findByText('계속 편집'))
    expect(editor().value).toBe(revised + '# changed')
    expect(requests.map(r => r.path)).toEqual(['export', 'preview', 'export'])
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
    await vi.waitFor(() => expect(editor().value).toBe(revised))
    expect(requests).toEqual([
      { path: 'export', body: { items: ['schedules'] } },
      { path: 'draft', body: { patch: 'morning', wake: 'at_tick', schedules: [
        { id: a.id, keeper: a.keeper }, { id: b.id, keeper: b.keeper },
      ] } },
    ])
    expect(button('apply').disabled).toBe(true)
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
    expect(button('apply').disabled).toBe(true)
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
      expect(button('apply').disabled).toBe(true)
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
    await vi.waitFor(() => expect(release).toBeTypeOf('function'))
    render(null, { container })
    bumpSessionEpoch()
    render(html`<${WorkflowPanel} />`, { container })
    await act(async () => release(response(exported)))
    expect(editor().value).toBe('')
    expect(button('compare').disabled).toBe(true)
  })
})
