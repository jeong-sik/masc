import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { AddonWorkshop, workshopDecisions } from './addon-workshop'
import { briefSchema, followKind, journalSchema } from './addon-workshop-contract'
import { referenceSchema } from './addon-workshop-reference'
import { readReceipt, workshopOffer, workshopRuns } from './addon-workshop-model'

const loadWiring = vi.hoisted(() => vi.fn())
vi.mock('../../patchbay/patchbay-relay', async importOriginal => ({
  ...await importOriginal<typeof import('../../patchbay/patchbay-relay')>(),
  defaultPatchbayTransport: { loadSnapshot: loadWiring },
}))

const scope = 'external_review_and_submit'
const bounded = { type: 'string', minLength: 1, maxLength: 200 }
const fixed = (value: string) => ({ type: 'string', const: value })
const choices = (...values: string[]) => ({ type: 'string', enum: values })
function closed(properties: Record<string, unknown>, required: string[]) {
  return { type: 'object', properties, required, additionalProperties: false }
}
const brief = closed({
  schema: fixed(briefSchema), mode: choices('delegate', 'propose'), revision: bounded,
  reader: closed({ who: bounded, stuck: bounded, goal: bounded, want: bounded, presentation: { type: 'array', items: bounded } }, []),
  reference: bounded, note: bounded,
}, ['schema', 'revision', 'mode'])
const schema = { type: 'object', oneOf: [
  closed({ kind: fixed('ask'), topic: { ...bounded, title: '그림 질문' }, confirm: choices('decline', scope), brief },
    ['kind', 'topic', 'confirm']),
  closed({ kind: fixed(followKind), run: bounded, expected_seq: { type: 'integer', minimum: 1 },
    operation: choices('resume', 'revise', 'stop', 'reopen', 'show_plans'), note: bounded, confirm: choices('decline', 'confirm_action', scope) },
  ['kind', 'run', 'expected_seq', 'operation', 'confirm']),
] }
const revision = 'b'.repeat(64)
const catalog = {
  schema: briefSchema, revision, limits: { who: 80, want: 200, note: 200 },
  goals: [{ id: 'flight', name: '날아가는 원리', question: '무엇이 달라질까?', check: '차이를 짚어 보기', example: '어디로 날아갈까?' }],
  templates: [{ id: 'bird', name: '비행', goal: 'flight', presentation: ['stages', 'basic'] }],
  ways: [{ id: 'stages', name: '단계별로 그리기' }], levels: { audience: [{ id: 'basic', name: '처음' }, { id: 'expert', name: '고급' }] },
}
const options = { kind: 'value', lane_id: 'studio/catalog', fields: { catalog } }
const library = { kind: 'value', lane_id: 'studio/library', observed_at: 15, fields: { pages: 1, planned: 0,
  library: { schema: 'masc.lane.library.v1', origin: 'https://example.invalid',
    items: [{ key: 'wing', kind: 'page', title: '날개', en: null }] } } }
const instance = { instance_id: 'studio', incarnation: 'studio', run_id: 'host', addon_id: 'lab', title: '그림',
  runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, revision: 'rev', observation_seq: 5, rows_count: 2 }
const coverage = [{ source_id: 'studio', incarnation: 'studio', complete: true }]
const controls = { schema: 'masc.lane.workshop.controls.v1', sequence: 17, operations: ['revise'], note_limit: 200, in_conversation: false }
const delivery = { service: 'enabled', page: true, gate: 'passed', review: 'passed', upload: 'not_submitted', publication: 'none' }
const progress = { schema: 'masc.lane.workshop.v1', headline: '제작본 보관', detail: '질문 하나', kind: 'closed', step: 'result',
  controls, delivery, journal: { schema: journalSchema, sequence: controls.sequence } }
const run = { kind: 'value', lane_id: 'studio/runs', subject_id: 'r1', observed_at: 50,
  fields: { run: 'r1', topic: '공기가 어떻게 움직일까?', dry: false, publication: 'not_submitted', workshop: progress } }
const refresh = vi.fn()
const mount = (rows: unknown[], enabled = true, source = coverage) => html`<${AddonWorkshop} epoch=${sessionEpoch.peek()}
  instance=${instance} rows=${rows} coverage=${source} wiring=${{ installationId: 'lab', runId: 'host' }} enabled=${enabled} unavailable=${null}
  offer=${workshopOffer(schema)} refresh=${refresh} showSettings=${vi.fn()} />`
const post = vi.fn(async (_url: string, req: RequestInit) => {
  if (!req?.body) return Response.json({ ignored: true })
  const data = JSON.parse(String(req.body))
  return Response.json({ ...data, incarnation: data.expected_incarnation, state: 'confirmed', result: { run: 'r1' } })
})
function click(name: RegExp) {
  fireEvent.click(screen.getByRole('button', { name }))
}
function open(summary: HTMLElement) {
  const detail = summary.closest('details')!
  detail.open = true
  fireEvent(detail, new Event('toggle'))
}
beforeEach(() => {
  resetAuthStateForTests()
  bumpSessionEpoch()
  authSession.value = makeSignedInSession()
  post.mockReset()
  loadWiring.mockReset()
  vi.stubGlobal('fetch', post)
})
afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})

it('keeps Keeper commands out of the form while preserving unrelated user operations', () => {
  const commands = ['plans', 'open', 'again', 'suggest_revision', 'stop', 'card', 'poll'].map(kind => closed({ kind: fixed(kind) }, ['kind']))
  const extra = closed({ kind: fixed('translate') }, ['kind'])
  const variants = [...schema.oneOf, ...commands, extra]
  expect(workshopOffer({ ...schema, oneOf: variants })?.otherActions).toEqual({ ...schema, oneOf: [extra] })
  expect(workshopOffer({ ...schema, oneOf: variants.slice(0, -1) })?.otherActions).toBeNull()
  const invalid = { ...brief, required: [...brief.required, 'reader'] }
  expect(workshopOffer({ ...schema, oneOf: [{ ...schema.oneOf[0], properties: {
    ...schema.oneOf[0]!.properties, brief: invalid } }] })).toBeNull()
})

it('reads the named reference without sending a draft and brings it back to the question being composed', async () => {
  const documents = { ...library, fields: { ...library.fields,
    library: { ...library.fields.library, reader: referenceSchema } } }
  const origin = library.fields.library.origin
  const article = { key: 'wing', title: '날개', origin, schema: referenceSchema, text: '자료 <button>작업 시작</button>' }
  post.mockImplementationOnce(async () => Response.json({ status: 'confirmed', result: { ...article, key: 'other' } }))
    .mockImplementationOnce(async () => Response.json({ status: 'confirmed', result: article }))
  render(mount([options, documents]))
  fireEvent.input(screen.getByLabelText('그림 질문'), { target: { value: run.fields.topic } })
  click(/^찾아보기$/)
  click(/날개 본문 읽기/)
  await screen.findByRole('alert')
  expect(screen.queryByText(article.text)).toBeNull()
  click(/^다시 읽기$/)
  await screen.findByText(article.text)
  expect(screen.queryByRole('button', { name: '작업 시작' })).toBeNull()
  for (const [, req] of post.mock.calls) {
    const sent = JSON.parse(String(req.body))
    expect(sent.arguments).toEqual({ tool: 'workshop_reference_v1', arguments: { operation: 'read', key: 'wing', origin } })
    expect(req.body).not.toContain(run.fields.topic)
  }
  click(/기준으로 질문 쓰기/)
  expect((screen.getByLabelText('그림 질문') as HTMLTextAreaElement).value).toBe(run.fields.topic)
  expect(screen.getByText('기준 작품 · 날개')).toBeDefined()
  expect(post).toHaveBeenCalledTimes(2)
})

it('carries the selected audience, an alternative plan request and the reference through explicit confirmation', async () => {
  const view = render(mount([options, library]))
  fireEvent.input(screen.getByLabelText('그림 질문'), { target: { value: run.fields.topic } })
  click(/기획안 먼저 보기/)
  open(screen.getByText(/독자·설명 목표/))
  fireEvent.change(screen.getByLabelText(/표현 예시로 시작/), { target: { value: 'bird' } })
  fireEvent.change(screen.getByLabelText(/독자 수준/), { target: { value: 'expert' } })
  fireEvent.input(screen.getByLabelText(/누가 읽을까요/), { target: { value: '관찰자' } })
  fireEvent.input(screen.getByLabelText(/비교할 공개 작품/), { target: { value: '날개' } })
  click(/날개 · wing/)
  click(/의뢰 내용 확인/)
  expect(post).not.toHaveBeenCalled()
  click(/동의하고 의뢰/)
  await waitFor(() => expect(refresh).toHaveBeenCalled())
  const request = JSON.parse(String(post.mock.calls[0]![1].body))
  expect(request.action).toEqual({ kind: 'ask', confirm: scope, topic: run.fields.topic, brief: {
    schema: briefSchema, revision, mode: 'propose', reference: 'wing',
    reader: { who: '관찰자', goal: 'flight', presentation: ['stages', 'expert'] },
  } })
  const receipt = { ...request, incarnation: 'studio', state: 'confirmed', result: { run: 'r1' } }
  expect(readReceipt({ ...receipt, action: { ...request.action, brief: { ...request.action.brief, mode: 'delegate' } } }, request).state).toBe('unverified')
  view.rerender(mount([{ ...run, fields: { ...run.fields, workshop: { ...progress, brief: request.action.brief } } }]))
  expect(screen.getByRole('button', { name: '수정 요청' })).toBeDefined()
})

it('lets the operator revise a matched published receipt after the work leaves the recent list', async () => {
  const ref = { schema: briefSchema, revision, mode: 'delegate' }
  const saved = { ...run.fields, stage: 'filed', status: 'ok', reused: true, publication: 'published', workshop: {
    ...progress, brief: ref, public_url: 'https://example.invalid/page',
    delivery: { ...delivery, upload: 'uploaded', publication: 'published' },
  } }
  post.mockImplementationOnce(async (_url, req) => Response.json({ ...JSON.parse(String(req.body)),
    incarnation: 'studio', state: 'confirmed', result: saved }))
  render(mount([options]))
  fireEvent.input(screen.getByLabelText('그림 질문'), { target: { value: run.fields.topic } })
  click(/의뢰 내용 확인/)
  click(/동의하고 의뢰/)
  await screen.findByRole('button', { name: '수정 요청' })
  expect(screen.getByRole('link', { name: /공개 페이지 열기/ }).getAttribute('href')).toBe(saved.workshop.public_url)
  click(/^수정 요청$/)
  expect(post).toHaveBeenCalledTimes(1)
  const request = JSON.parse(String(post.mock.calls[0]![1].body))
  const unmatched = { ...saved, topic: undefined }
  expect(readReceipt({ ...request, incarnation: 'studio', state: 'confirmed', result: unmatched }, request).state).toBe('unverified')
})

it('does not silently rebind a reviewed brief to another catalogue or worker', () => {
  const view = render(mount([options]))
  fireEvent.input(screen.getByLabelText('그림 질문'), { target: { value: run.fields.topic } })
  click(/의뢰 내용 확인/)
  view.rerender(mount([{ ...options, lane_id: 'elsewhere/catalog' }]))
  expect((screen.getByRole('button', { name: /동의하고 의뢰/ }) as HTMLButtonElement).disabled).toBe(true)
  expect(post).not.toHaveBeenCalled()
})

it('ties the plan to its own pending card and drops the link after the decision', () => {
  const pending = { ...progress, step: 'intake', kind: 'waiting', plan_id: 'card-1',
    delivery: { ...delivery, page: false, gate: 'pending', review: 'pending', upload: 'pending' },
    brief: { schema: briefSchema, revision, mode: 'propose' },
    plans: { recommended: { label: 'X', approach: 'A' }, alternative: { label: 'Y', approach: 'B' }, choice: null, reason: 'C' } }
  const record = { ...run, fields: { ...run.fields, publication: null, workshop: pending } }
  const ask = { declaration_id: 'install-1', title: 'Planning', ask_id: 'card-1', asked_at: 1, keeper: null, context: null, questions: [{
    questionId: 'approach', header: '기획안', prompt: '어떻게 보여 줄까요?', mode: 'single' as const, freeTextHint: null,
    choices: ['recommended', 'alternative'].map(choiceId => ({ choiceId, label: choiceId, description: null })),
  }] }
  const decisions = (item: unknown) => workshopDecisions('install-1', [ask], workshopRuns('studio', [{ ...record, fields: { ...record.fields, workshop: item } }]))
  expect(decisions(pending).get(ask.ask_id)?.run.id).toBe('r1')
  const local = { ...pending, delivery: { ...pending.delivery, service: 'disabled', upload: 'disabled' } }
  const offline = { ...record, fields: { ...record.fields, dry: true, workshop: local } }
  expect(workshopDecisions('install-1', [ask], workshopRuns('studio', [offline])).get(ask.ask_id)?.run.id).toBe('r1')
  expect(decisions(local).size).toBe(0)
  expect(decisions({ ...pending, plans: { ...pending.plans, choice: 'recommended' } }).size).toBe(0)
  expect(decisions({ ...pending, brief: { ...pending.brief, mode: 'delegate' } }).size).toBe(0)
  ask.questions[0]!.questionId = 'visibility'
  expect(decisions(pending).size).toBe(0)
})

it('keeps stop available but requires matching submission settings to start new work', async () => {
  const working = { ...progress, kind: 'waiting', step: 'make',
    delivery: { ...delivery, service: 'disabled', page: false, upload: 'disabled', gate: 'pending', review: 'pending' },
    controls: { ...controls, operations: ['revise', 'resume', 'stop'] } }
  render(mount([{ ...run, fields: { ...run.fields, dry: true, publication: null, workshop: working } }]))
  expect(screen.getByText(/제출 설정이 달라/)).toBeDefined()
  expect(screen.queryByRole('button', { name: /^(수정 요청|이어서 제작)$/ })).toBeNull()
  click(/^작업 중단$/)
  expect(post).not.toHaveBeenCalled()
  click(/^중단 확인$/)
  await screen.findByText(/요청이 반영됐습니다/)
  expect(post).toHaveBeenCalledTimes(1)
  expect(JSON.parse(String(post.mock.calls[0]![1].body)).action).toEqual(
    { kind: followKind, run: 'r1', operation: 'stop', expected_seq: 17, confirm: 'confirm_action' })
})

it('keeps draft text but asks again before revising a newer observation', async () => {
  const view = render(mount([run]))
  click(/^수정 요청$/)
  const editor = within(screen.getByRole('region', { name: '수정 요청' })).getByRole('textbox')
  fireEvent.input(editor, { target: { value: '두 번째 그림을 확대해 주세요' } })
  const newer = { ...progress, journal: { ...progress.journal, sequence: 18 }, controls: { ...controls, sequence: 18 } }
  view.rerender(mount([{ ...run, fields: { ...run.fields, workshop: newer } }]))
  expect(screen.getByText(/작업 기록이 바뀌었습니다/)).toBeDefined()
  expect(screen.queryByRole('button', { name: /비용·제출 범위/ })).toBeNull()
  click(/^수정 요청$/)
  expect(screen.getByDisplayValue('두 번째 그림을 확대해 주세요')).toBeDefined()
  expect(post).not.toHaveBeenCalled()
  click(/비용·제출 범위/)
  await screen.findByText(/요청이 반영됐습니다/)
  expect(JSON.parse(String(post.mock.calls[0]![1].body)).action).toEqual(
    { kind: followKind, run: 'r1', operation: 'revise', expected_seq: 18, note: '두 번째 그림을 확대해 주세요', confirm: scope })
})

it('requires a change and fresh consent, posts once, then only reads after an uncertain response', async () => {
  post.mockImplementationOnce(async () => Response.json({}, { status: 503 }))
  const view = render(mount([run]))
  click(/^수정 요청$/)
  const region = within(screen.getByRole('region', { name: '수정 요청' }))
  const submit = region.getByRole('button', { name: /비용·제출 범위/ })
  expect((submit as HTMLButtonElement).disabled).toBe(true)
  fireEvent.input(region.getByRole('textbox'), { target: { value: '바람의 방향을 표시' } })
  fireEvent.click(submit)
  fireEvent.click(submit)
  const sent = JSON.parse(String(post.mock.calls[0]![1].body))
  expect(sent.action).toEqual({ kind: followKind, run: 'r1', operation: 'revise', note: '바람의 방향을 표시',
    expected_seq: 17, confirm: scope })
  await waitFor(() => expect(post.mock.calls.some(([url]) => url.includes('request_id='))).toBe(true))
  expect(post.mock.calls.filter(([, req]) => req.method === 'POST')).toHaveLength(1)
  view.unmount()
  render(mount([run]))
  expect(screen.queryByRole('button', { name: '수정 요청' })).toBeNull()
})

it('diagnoses the waiting desk in place without starting work or mistaking another patch for its path', async () => {
  const current = { ...run, fields: { ...run.fields, publication: null, workshop: { ...progress,
    awaiting: { port: 'illustrate', since: 100 }, controls: { ...controls, operations: ['stop'] },
    kind: 'waiting', step: 'make', delivery: { ...delivery, page: false, gate: 'pending', review: 'pending', upload: 'pending' },
  } } }
  const entries = [current, { ...options, fields: { catalog: { ...catalog,
    outlets: [{ port: 'illustrate', label: '자료 시각화' }, { port: 'ending', label: '다른 역할' }] } } }]
  loadWiring.mockResolvedValue({ ok: true, value: { patches: [], groups: [], refusedGroups: [], refusedPatches: [] } })
  const view = render(mount(entries))
  expect(loadWiring).not.toHaveBeenCalled()
  click(/이 단계의 연결 확인/)
  await screen.findByText(/직접 연결 없음/)
  expect(screen.queryByText('다른 역할')).toBeNull()
  expect(post).not.toHaveBeenCalled()
  view.rerender(mount(entries, true, []))
  expect(screen.queryByText(/직접 연결 없음/)).toBeNull()
})

it('does not let a stale observation or a read-only user run a control', () => {
  const view = render(mount([run], true, []))
  expect((screen.getByRole('button', { name: '수정 요청' }) as HTMLButtonElement).disabled).toBe(true)
  view.rerender(mount([run], false))
  click(/^수정 요청$/)
  expect(post).not.toHaveBeenCalled()
})

it('offers a journal suggestion again after the refusal has been dismissed', async () => {
  const change = '설명을 그림 아래에 두세요'
  post.mockImplementationOnce(async () => Response.json({ status: 'confirmed', result: {
    schema: journalSchema, run: 'r1', sequence: 17, attempts: [{ attempt: 1, suggestion: change, rounds: [], sessions: [] }],
  } })).mockImplementationOnce(async (_url, init) => {
    const req = JSON.parse(String(init.body))
    return Response.json({ ...req, incarnation: req.expected_incarnation, state: 'failed_before_effect' })
  })
  render(mount([{ ...run, fields: { ...run.fields, workshop: { ...progress,
    journal: { ...progress.journal, suggested: true } } } }]))
  open(screen.getByText(/수정 제안 · 담당자별 작업/))
  await screen.findByText(change)
  click(/^제안으로 수정 요청 쓰기$/)
  click(/비용·제출 범위/)
  await screen.findByText(/요청을 실행하지 않았습니다/)
  expect(screen.queryByRole('button', { name: '제안으로 수정 요청 쓰기' })).toBeNull()
  click(/^닫기$/)
  click(/^제안으로 수정 요청 쓰기$/)
  expect(screen.getByDisplayValue(change)).toBeDefined()
  expect(post).toHaveBeenCalledTimes(2)
})

it.each([['revise', '수정 요청'], ['resume', '이어서 제작']])('opens the latest suggestion for %s without starting work', async (op, title) => {
  const change = '둘째 장면에 바람 방향을 표시해 주세요'
  post.mockImplementation(async () => Response.json({ status: 'confirmed', result: {
    schema: journalSchema, run: 'r1', sequence: 17, attempts: [
      { attempt: 1, suggestion: '지난 제안', rounds: [], sessions: [] },
      { attempt: 2, suggestion: change, rounds: [], sessions: [] },
    ],
  } }))
  render(mount([{ ...run, fields: { ...run.fields, workshop: { ...progress,
    journal: { ...progress.journal, suggested: true }, controls: { ...controls, operations: [op] } } } }]))
  expect(screen.queryByText(change)).toBeNull()
  open(screen.getByText(/수정 제안 · 담당자별 작업/))
  await screen.findByText(change)
  click(/^제안으로 수정 요청 쓰기$/)
  const editor = within(screen.getByRole('region', { name: title })).getByRole('textbox') as HTMLTextAreaElement
  expect(editor.value).toBe(change)
  fireEvent.input(editor, { target: { value: '직접 다듬은 제안' } })
  expect(editor.value).toBe('직접 다듬은 제안')
  expect(post).toHaveBeenCalledTimes(1)
})

it('reads only matching private records and releases them when the evidence changes', async () => {
  const answer = '원래 제목을 가리면 방향을 모르겠어요'
  const raw = { schema: journalSchema, run: 'r1', sequence: 17, attempts: [{ attempt: 1, rounds: [], sessions: [
    { role: 'build', session: 'build-1', state: 'recorded', keeper: 'one', model: 'm', started: 1, assigned: 2, ended: 3 },
    { role: 'review', session: 'review-1', state: 'recorded', keeper: 'two', model: 'm' },
    { role: 'reader', session: 'review-reader', state: 'recorded', keeper: null, model: null, reading: {
      slot: 'eyes', questions: [{ plate: 1, question: '바람은 어디에서 불까요?' }], frames: [], answers: [{ plate: 1, answer, stuck: '시작점' }] } },
  ] }] }
  post.mockImplementation(async () => Response.json({ status: 'confirmed', result: raw }))
  const v = render(mount([run]))
  expect(post).not.toHaveBeenCalled()
  open(screen.getByText(/담당자별 작업/))
  await screen.findByText(answer)
  expect(screen.getByText('바람은 어디에서 불까요?')).toBeDefined()
  expect(screen.getByText(/같은 모델이 보고/)).toBeDefined()
  click(/이 지점으로 수정 요청 쓰기/)
  const region = within(screen.getByRole('region', { name: '수정 요청' }))
  expect((region.getByRole('textbox') as HTMLTextAreaElement).value).toContain('시작점')
  expect(post).toHaveBeenCalledTimes(1)
  fireEvent.click(region.getByRole('button', { name: '취소' }))
  const query = JSON.parse(String(post.mock.calls[0]![1].body))
  expect(query.arguments).toEqual({ tool: 'workshop_journal_v1', arguments: { operation: 'inspect', run: 'r1', expected_seq: 17 } })
  v.rerender(mount([{ ...run, fields: { ...run.fields, workshop: { ...progress,
    journal: { ...progress.journal, sequence: 18 }, controls: { ...controls, sequence: 18 } } } }]))
  await screen.findByRole('alert')
  expect(screen.queryByText(answer)).toBeNull()
})
