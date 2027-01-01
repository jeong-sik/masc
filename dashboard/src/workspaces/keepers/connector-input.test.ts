// @vitest-environment jsdom
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { observerFrame, resetObserverStateForTests, type ObserverFrame } from '../../core/observer'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { decisionPage, inputRow } from './connector-decision-model'
import { DecisionPanel } from './connector-decision-panel'
import { useTimelineDecisions, type DecisionControls } from './connector-decision-read'
import { answerInput, loadInputRequests, parseInputRequests, type InputField } from './connector-input'
import { formatProblem } from './connector-input-format'
import { emptyForm, formAnswer, validateField } from './connector-input-draft'
import { groupDecisions, timelineOptions } from './connector-timeline-model'

const readers = new Set(['studio'])
const fields: InputField[] = [
  { name: 'name', title: '요청자', type: 'string', minLength: 2, required: true },
  { name: 'count', type: 'integer', minimum: 0, default: 0, required: true },
  { name: 'notify', type: 'boolean', required: true, default: false },
  { name: 'reason', type: 'string', required: false },
  { name: 'region', type: 'string', required: true, options: [{ value: 'kr', title: '서울' }] },
  { name: 'teams', type: 'array', required: false, options: [{ value: 'ui', title: '화면' }, { value: 'db', title: '저장소' }] },
]
const form = { message: '검토자와 대상 팀을 선택하세요.', fields }
const request = {
  id: 'id-1', keeper: 'studio', provider: 'github', label: 'GitHub', server: 'https://mcp.example.org',
  account: 'team-a', tool: 'pull_request_read', requested_at: '2026-12-15T09:10:11Z', remaining_seconds: 60,
  arguments: { owner: 'Demo', repo: 'App', method: 'get_diff', pullNumber: 5, token: '[REDACTED]' },
  prompt: { kind: 'forms', forms: [form] },
}
const parse = (...pending: unknown[]) => parseInputRequests(JSON.stringify({ pending }), 10)

describe('connector prompt contract', () => {
  it('keeps tool and project keys consistent with calls, even without a catalog', () => {
    const item = parseInputRequests(JSON.stringify({ pending: [request] }).replace('"pullNumber":5', '"pullNumber":9876543210987654321'), 10)[0]!
    expect(item).toMatchObject({ arguments: { pullNumber: 9876543210987654321n }, expires: 60010 })
    const canonical = inputRow(item)
    const rows = groupDecisions([canonical], [])
    expect(rows[0]?.request).toBe(canonical)
    expect(rows[0]?.scopes).toMatchObject([
      { group: 'project', label: 'demo/app' }, { group: 'account', service: 'github', label: 'studio / team-a' },
    ])
    for (const tool of ['github_pull_request_read', 'github_pull_request_read:get_diff']) {
      const options = timelineOptions(rows, { services: ['github'], tool, query: 'team-a' })
      expect(options.results).toEqual(rows)
      expect(Array.from(options.tools.keys())).toContain('github_pull_request_read:get_diff')
    }
    expect(timelineOptions(rows, { tool: 'github_pull_request_read:get_files' }).results).toHaveLength(0)
  })

  it('shows the call as the server masked it, whole', () => {
    const shown = { token: '[REDACTED]', text: 'Bearer tokens open the door; ./next.sh' }
    expect(parse({ ...request, arguments: shown })[0]?.arguments).toEqual(shown)
  })

  it('excludes ambiguous addresses and malformed prompts without downgrading them to a resume', () => {
    expect(() => parseInputRequests('{"pending":[],"pending":[]}', 1)).toThrow()
    const rows = parse(request, { ...request, keeper: 'other' },
      { ...request, id: '2', prompt: { kind: 'state', forms: [] } },
      { ...request, id: '3', prompt: { kind: 'forms', forms: [{ ...form, fields: [...fields, fields[0]] }] } },
      { ...request, id: '4', server: 'https://user@example.org' },
      { ...request, id: '5', prompt: { kind: 'forms', forms: [{ ...form, fields: [{ ...fields[0], name: 'password' }] }] } },
      { ...request, id: '6', server: 'https://example.org/connect?mode=silent' },
      { ...request, id: '7', prompt: { kind: 'forms', forms: [] } },
      { ...request, id: '8' })
    const page = decisionPage(rows.map(row => row && inputRow(row)))
    expect(page.issue).toBeTruthy()
    expect(page.rows.map(row => row.requestId)).toEqual(['8'])
  })

  it('applies the same format examples as Keeper_mcp_form to field feedback', () => {
    const file = readFileSync(resolve(__dirname, '../../../../test/fixtures/connector-input-formats.json'), 'utf8')
    const cases: Record<NonNullable<InputField['format']>, { yes: string[]; no: string[] }> = JSON.parse(file)
    for (const format of ['email', 'uri', 'date', 'date-time'] as const) {
      for (const value of cases[format].yes) expect(formatProblem(format, value), value).toBeNull()
      for (const value of cases[format].no) expect(formatProblem(format, value), value).toBeTruthy()
    }
  })

  it('distinguishes empty, absent and false values and rejects changed numbers or invalid dates', () => {
    expect(formAnswer(form, emptyForm)).toBeNull()
    const optional = { ...form, fields: fields.filter(item => item.name !== 'region' && item.name !== 'name') }
    expect(formAnswer(optional, emptyForm)).toEqual({ action: 'accept', content: { count: 0, notify: false } })
    const edits = new Map<string, string | string[]>([['reason', ''], ['teams', []]])
    expect(formAnswer(optional, { ...emptyForm, edits })).toEqual({
      action: 'accept', content: { count: 0, notify: false, reason: '', teams: [] },
    })
    const field = { name: 'n', required: true }
    for (const n of ['1.0000000000000001', '1e-5000', '3.1e999', '9007199254740993', '0x20']) {
      expect(validateField({ ...field, type: 'number' }, n)).toHaveProperty('error')
    }
    expect(validateField({ ...field, type: 'number' }, '-023.500e-2')).toEqual({ value: -0.235 })
    expect(validateField({ ...field, type: 'integer' }, '1.25')).toHaveProperty('error')
    expect(validateField({ ...field, type: 'string', maxLength: 1 }, '👀')).toEqual({ value: '👀' })
    expect(validateField({ ...field, type: 'string', format: 'date' }, '2026-02-29')).toHaveProperty('error')
    expect(validateField({ ...field, type: 'string', format: 'date-time' }, '2028-02-29T00:00:00+09:00')).toHaveProperty('value')
    expect(validateField(fields[5]!, ['db', 'db'])).toHaveProperty('error')
  })
})

const listeners = new Set<(frame: ObserverFrame) => void>()
vi.mock('../../core/observer', async importOriginal => ({
  ...await importOriginal<typeof import('../../core/observer')>(),
  subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
    listeners.add(listener)
    return () => { listeners.delete(listener) }
  },
}))

async function changed(keeper: string) {
  const frame = observerFrame('message', JSON.stringify({
    type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'connector_inputs', scope: ['keeper', keeper],
  }))
  await act(async () => { for (const listener of listeners) listener(frame) })
}

function dashboard(initial: unknown[] = [request]) {
  const data = { pending: initial, status: 200, posts: [] as unknown[], gets: 0, response: (): Response | Promise<Response> =>
    Response.json({ id: request.id, state: 'recorded', decision: ['accept'] }) }
  vi.stubGlobal('fetch', vi.fn(async (path: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(path instanceof Request ? path.url : String(path), 'http://localhost')
    if (url.pathname === '/api/v1/connector-inputs') {
      if (init?.method === 'POST') {
        data.posts.push(JSON.parse(String(init.body)))
        return data.response()
      }
      data.gets++
      return Response.json({ pending: data.pending }, { status: data.status })
    }
    if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') {
      return Response.json({ data: { keeperAsks: { __typename: 'KeeperAsksList', returned: 0, olderByKeeper: [], asks: [] } } })
    }
    return Response.json({ data: { keeperToolApprovals: [] } })
  }))
  let current: DecisionControls
  function Reader({ hidden }: { hidden: boolean }) {
    current = useTimelineDecisions(readers, true)
    return html`<div>
      ${current.feedback && html`<span role="status">${current.feedback.message}</span>`}
      ${!hidden && current.rows.map(row => html`<${DecisionPanel} key=${row.id} row=${row} controls=${current} />`)}
    </div>`
  }
  const view = render(html`<${Reader} hidden=${false} />`)
  const button = (name: string | RegExp) => view.getByRole('button', { name }) as HTMLButtonElement
  const type = (value: string) => fireEvent.change(view.getByRole('textbox', { name: /요청자/ }), { target: { value } })
  const refresh = () => waitFor(() => expect(current.pending).toBe(false))
  return { data, view, button, type, refresh, controls: () => current, hide: (hidden: boolean) => view.rerender(html`<${Reader} hidden=${hidden} />`) }
}

describe('live MCP answers', () => {
  beforeEach(() => { authSession.value = makeSignedInSession() })
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    vi.useRealTimers()
    vi.restoreAllMocks()
    resetObserverStateForTests()
    resetAuthStateForTests()
  })

  it('retains this draft through filters and a refresh, posts only the intended values once', async () => {
    const { view, data, button, type, refresh, hide, controls } = dashboard([request, { ...request, keeper: 'other', id: 'id-2' }])
    await refresh()
    expect(view.queryAllByRole('link')).toHaveLength(0)
    expect(button('응답 보내기').disabled).toBe(true)
    type('한')
    fireEvent.click(button(/서울/))
    fireEvent.click(button(/저장소/))
    fireEvent.click(button(/화면/))
    expect(button('응답 보내기').disabled).toBe(true)
    type('한글')
    hide(true)
    expect(view.queryByRole('textbox', { name: /요청자/ })).toBeNull()
    await changed('other')
    expect(data.gets).toBe(1)
    data.pending = [{ ...request, remaining_seconds: 45 }]
    await changed('studio')
    await refresh()
    hide(false)
    expect(view.getByDisplayValue('한글')).toBeTruthy()
    data.pending = []
    const submit = button('응답 보내기')
    expect(submit.disabled).toBe(false)
    fireEvent.click(submit)
    fireEvent.click(submit)
    await view.findByRole('status')
    await refresh()
    expect(controls().feedback?.ok).toBe(true)
    expect(data.posts).toEqual([{ id: request.id, response: [{ action: 'accept', content: {
      name: '한글', count: 0, notify: false, region: 'kr', teams: ['db', 'ui'],
    } }] }])
    expect(view.queryByText(form.message)).toBeNull()
    expect(localStorage.length).toBe(0)
  })

  it.each([408, 429, 503])('hides drafts during HTTP %i, restores the same question and drops edits on lost access', async status => {
    const { view, data, controls, type, refresh } = dashboard()
    await refresh()
    type('private draft')
    const original = controls()
    data.status = status
    await changed('studio')
    await refresh()
    expect(view.queryAllByRole('textbox')).toHaveLength(0)
    await original.submit(original.rows[0]!, { kind: 'input', response: 'stop' })
    expect(data.posts).toHaveLength(0)
    data.status = 200
    await changed('studio')
    await refresh()
    expect(view.getByDisplayValue('private draft')).toBeTruthy()
    data.status = 403
    await changed('studio')
    await refresh()
    data.status = 200
    await changed('studio')
    await refresh()
    expect(view.queryByDisplayValue('private draft')).toBeNull()
  })

  it('releases a stalled read for the next invalidation and sends an ambiguous POST only once', async () => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    const never = () => new Promise<Response>(() => {})
    const fetch = vi.fn(never).mockImplementationOnce(never)
      .mockResolvedValueOnce(Response.json({ pending: [request] }))
    vi.stubGlobal('fetch', fetch)
    const signal = new AbortController().signal
    const hung = loadInputRequests(signal)
    await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS)
    expect(await hung).toBeNull()
    const item = (await loadInputRequests(signal))?.[0]!
    expect(item.id).toBe(request.id)
    const submit = answerInput(item, 'stop')
    await vi.advanceTimersByTimeAsync(DEFAULT_POST_TIMEOUT_MS)
    expect((await submit).ok).toBe(false)
    expect(fetch).toHaveBeenCalledTimes(3)
  })

  it('does not reattach a draft that expired while the service was unreachable', async () => {
    const now = vi.spyOn(performance, 'now').mockReturnValue(500)
    const { view, data, type, refresh } = dashboard()
    await refresh()
    type('temporary note')
    data.status = 503
    await changed('studio')
    await refresh()
    now.mockReturnValue(60501)
    data.status = 200
    await changed('studio')
    await refresh()
    expect(view.getByRole('textbox', { name: /요청자/ })).toBeTruthy()
    expect(view.queryByDisplayValue('temporary note')).toBeNull()
  })

  it('shows field errors and preserves different choice wire values through submission', async () => {
    const names = ['A B', 'A  B', ' ', '']
    const prompt = { kind: 'forms', forms: [{ message: 'Address', fields: [
      { name: 'site', required: true, type: 'string', format: 'uri', default: 'https:///path' },
      { name: 'choice', required: true, type: 'string', options: names.map(value => ({ value, title: value })) },
    ] }] }
    const { view, data, button, refresh } = dashboard([{ ...request, prompt }])
    await refresh()
    const uri = view.getByRole('textbox')
    expect(uri.getAttribute('aria-invalid')).toBe('true')
    expect(button('A B')).toBeTruthy()
    expect(button('"\\u0020"')).toBeTruthy()
    expect(button('""')).toBeTruthy()
    fireEvent.click(button('"A\\u0020\\u0020B"'))
    expect(button('응답 보내기').disabled).toBe(true)
    fireEvent.change(uri, { target: { value: 'https://site.example' } })
    fireEvent.click(button('응답 보내기'))
    await view.findByRole('status')
    expect(data.posts).toEqual([{ id: request.id, response: [{ action: 'accept', content: { choice: 'A  B', site: 'https://site.example' } }] }])
  })

  it('renders supplementary format characters without colliding or changing their submitted value', async () => {
    const options = ['\u{e0061}', '\u{e0062}'].map(value => ({ value, title: value }))
    const prompt = { kind: 'forms', forms: [{ message: 'Tags', fields: [
      { name: 'tag', required: true, type: 'string', options },
    ] }] }
    const { view, data, button, refresh } = dashboard([{ ...request, prompt }])
    await refresh()
    expect(button('"\\udb40\\udc61"')).toBeTruthy()
    fireEvent.click(button('"\\udb40\\udc62"'))
    fireEvent.click(button('응답 보내기'))
    await view.findByRole('status')
    expect(data.posts).toEqual([{ id: request.id, response: [{ action: 'accept', content: { tag: '\u{e0062}' } }] }])
  })

  it('invalidates the stale submit handler and drops the draft after a binding change', async () => {
    const { data, controls, type, view, refresh } = dashboard()
    await refresh()
    type('first account')
    const previous = controls()
    const row = previous.rows[0]!
    data.pending = [{ ...request, account: 'team-b' }]
    await changed('studio')
    await refresh()
    expect(view.queryByDisplayValue('first account')).toBeNull()
    await previous.submit(row, { kind: 'input', response: 'stop' })
    expect(data.posts).toHaveLength(0)
    const item = parse(request)[0]!
    expect((await answerInput({ ...item, expires: performance.now() }, 'stop')).ok).toBe(false)
    expect(data.posts).toHaveLength(0)
  })

  it.each([
    ['different prompt', 'another', ['decline', 'accept'], 200],
    ['reversed actions', request.id, ['accept', 'decline'], 200],
    ['partial actions', request.id, ['decline'], 200],
    ['different decision', request.id, 'stop', 200],
    ['missing decision', request.id, undefined, 200],
    ['provisional answer', request.id, ['decline', 'accept'], 202],
  ] as const)('keeps mixed decisions in order and rejects %s', async (_case, id, decision, status) => {
    const prompt = { kind: 'forms', forms: [form, { message: '두 번째', fields: [] }] }
    const { data, view, button, refresh, controls } = dashboard([{ ...request, prompt }])
    await refresh()
    data.response = () => Response.json({ id, state: 'recorded', decision }, { status })
    fireEvent.click(view.getAllByRole('button', { name: '이 질문 거절' })[0]!)
    fireEvent.click(button('응답 보내기'))
    await view.findByRole('status')
    expect(controls().feedback?.ok).toBe(false)
    expect(data.posts).toEqual([{ id: request.id, response: [{ action: 'decline' }, { action: 'accept', content: {} }] }])
  })

  it.each([['이어서 실행', 'resume'], ['여기서 중단', 'stop']])('requires an explicit %s for a state-only continuation', async (action, response) => {
    const { data, button, refresh, view, controls } = dashboard([{ ...request, prompt: { kind: 'state' } }])
    data.response = () => Response.json({ id: request.id, state: 'recorded', decision: response })
    await refresh()
    expect(data.posts).toEqual([])
    fireEvent.click(button(action))
    await view.findByRole('status')
    expect(controls().feedback?.ok).toBe(true)
    expect(data.posts).toEqual([{ id: request.id, response }])
  })

  it('does not treat a resume receipt as stopping the tool for the same prompt', async () => {
    const { data, button, refresh, view, controls } = dashboard([{ ...request, prompt: { kind: 'state' } }])
    data.response = () => Response.json({ id: request.id, state: 'recorded', decision: 'resume' })
    await refresh()
    fireEvent.click(button('여기서 중단'))
    await view.findByRole('status')
    expect(controls().feedback?.ok).toBe(false)
    expect(data.posts).toEqual([{ id: request.id, response: 'stop' }])
  })

  it('can stop the next step when its event arrives before the first receipt', async () => {
    const { data, view, button, refresh, controls } = dashboard()
    await refresh()
    let complete!: (response: Response) => void
    const first = new Promise<Response>(resolve => { complete = resolve })
    data.response = () => first
    fireEvent.click(button('거절 전달'))
    await waitFor(() => expect(data.posts).toHaveLength(1))
    await changed('studio')
    await refresh()
    expect(button('거절 전달').matches(':disabled')).toBe(true)
    data.pending = [{ ...request, id: 'step-2', prompt: { kind: 'state' }, remaining_seconds: 30 }]
    await changed('studio')
    await refresh()
    const stop = button('여기서 중단')
    expect(stop.matches(':disabled')).toBe(false)
    data.response = () => Response.json({ id: 'step-2', state: 'recorded', decision: 'stop' })
    data.pending = []
    fireEvent.click(stop)
    await view.findByRole('status')
    await refresh()
    expect(controls().feedback?.message).toContain('중단 요청을 접수했습니다.')
    await act(async () => { complete(Response.json({ id: request.id, state: 'recorded', decision: ['decline'] })) })
    expect(controls().feedback?.message).toContain('중단 요청을 접수했습니다.')
    expect(data.posts).toEqual([
      { id: request.id, response: [{ action: 'decline' }] },
      { id: 'step-2', response: 'stop' },
    ])
  })

  it('keeps prior input separate when a different unanswered form follows a stop', async () => {
    const { data, view, button, type, refresh } = dashboard()
    await refresh()
    type('첫 질문')
    fireEvent.click(button(/서울/))
    data.pending = [{ ...request, id: 'another' }]
    data.response = () => Response.json({ id: request.id, state: 'recorded', decision: 'stop' })
    fireEvent.click(button('여기서 중단'))
    await view.findByRole('status')
    await refresh()
    expect(data.posts).toEqual([{ id: request.id, response: 'stop' }])
    expect(view.queryByDisplayValue('첫 질문')).toBeNull()
    expect(button('응답 보내기').disabled).toBe(true)
  })

  it('inspects server-masked tool arguments via StructuredPayloadView without client re-redaction while preserving 64-bit bigint values', async () => {
    const serverMaskedRequest = {
      ...request,
      arguments: {
        ...request.arguments,
        command: 'curl -H "Authorization: Bearer [REDACTED]" https://api.example.com/deploy && ./next.sh',
        credentials: { host: 'prod.db.internal', user: 'readonly', password: '[REDACTED]' },
      },
    }
    const rawPending = JSON.stringify({ pending: [serverMaskedRequest] }).replace('"pullNumber":5', '"pullNumber":9876543210987654321')
    vi.stubGlobal('fetch', vi.fn(async (path: RequestInfo | URL) => {
      const url = new URL(path instanceof Request ? path.url : String(path), 'http://localhost')
      if (url.pathname === '/api/v1/connector-inputs') {
        return new Response(rawPending, { headers: { 'Content-Type': 'application/json' } })
      }
      if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') {
        return Response.json({ data: { keeperAsks: { __typename: 'KeeperAsksList', returned: 0, olderByKeeper: [], asks: [] } } })
      }
      return Response.json({ data: { keeperToolApprovals: [] } })
    }))
    let current: DecisionControls
    function Reader() {
      current = useTimelineDecisions(readers, true)
      return html`<div>${current.rows.map(row => html`<${DecisionPanel} key=${row.id} row=${row} controls=${current} />`)}</div>`
    }
    const view = render(html`<${Reader} />`)
    await waitFor(() => expect(current.pending).toBe(false))
    const details = view.container.querySelector<HTMLDetailsElement>('details.ci-original')!
    expect(details).not.toBeNull()
    details.open = true
    const payload = view.getByTestId('connector-input-arguments')
    expect(payload.textContent).toContain('9876543210987654321')
    expect(payload.textContent).toContain('"owner"')
    expect(payload.textContent).toContain('https://api.example.com/deploy && ./next.sh')
    expect(payload.textContent).toContain('prod.db.internal')
    expect(payload.textContent).toContain('readonly')
    expect(payload.textContent).not.toContain('[object Object]')
    const rawBtn = payload.querySelector<HTMLButtonElement>('[data-testid="spv-mode-raw"]')!
    fireEvent.click(rawBtn)
    const rawText = payload.querySelector('pre')?.textContent ?? ''
    expect(rawText).toContain('"pullNumber": 9876543210987654321')
    expect(rawText).toContain('https://api.example.com/deploy && ./next.sh')
    expect(rawText).toContain('prod.db.internal')
    expect(rawText).toContain('readonly')
  })
})
