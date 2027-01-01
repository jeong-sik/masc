import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  laneAddonActionStatusRelayData,
  laneAddonActionStatusRelayUnavailable,
  laneAddonActionStatusVars,
} from '../../test-support/lane-addons-graphql'
import { AddonWorkshop, workshopDecisions, workshopReply } from './addon-workshop'
import { briefSchema, followKind, journalSchema } from './addon-workshop-contract'
import {
  brief, catalog, closed, controls, coverage, delivery, fixed, instance, options, progress, revision, run, schema, scope,
} from './addon-workshop.test-fixture'
import { referenceSchema } from './addon-workshop-reference'
import { WorkshopJournal } from './addon-workshop-journal'
import { readReceipt, workshopOffer, workshopRuns } from './addon-workshop-model'

const loadWiring = vi.hoisted(() => vi.fn())
vi.mock('../../patchbay/patchbay-relay', async importOriginal => ({
  ...await importOriginal<typeof import('../../patchbay/patchbay-relay')>(),
  defaultPatchbayTransport: { loadSnapshot: loadWiring },
}))

const library = { kind: 'value', lane_id: 'studio/library', observed_at: 15, fields: { pages: 1, planned: 0,
  library: { schema: 'masc.lane.library.v1', origin: 'https://example.invalid',
    items: [{ key: 'wing', kind: 'page', title: '날개', en: null }] } } }
const refresh = vi.fn()
const mount = (rows: unknown[], enabled = true, source = coverage) => html`<${AddonWorkshop} epoch=${sessionEpoch.peek()}
  instance=${instance} rows=${rows} coverage=${source} wiring=${{ installationId: 'lab', runId: 'host' }} enabled=${enabled} unavailable=${null}
  offer=${workshopOffer(schema)} refresh=${refresh} showSettings=${vi.fn()} />`
const post = vi.fn(async (url: string, req: RequestInit) => {
  if (laneAddonActionStatusVars(url, req) !== null) {
    return Response.json(laneAddonActionStatusRelayUnavailable('not found'))
  }
  if (!req?.body) return Response.json({ ignored: true })
  const data = JSON.parse(String(req.body))
  return Response.json({ ...data, incarnation: data.expected_incarnation, state: 'confirmed', result: { run: 'r1' } })
})
function observe(sequence: number, operations = controls.operations) {
  const workshop = { ...progress, journal: { ...progress.journal, sequence }, controls: { ...controls, sequence, operations } }
  return { ...run, fields: { ...run.fields, workshop } }
}

function click(name: RegExp) {
  fireEvent.click(screen.getByRole('button', { name }))
}
async function open(summary: HTMLElement) {
  const detail = summary.closest('details')!
  await act(async () => {
    const toggled = new Promise<void>(resolve => detail.addEventListener('toggle', () => resolve(), { once: true }))
    fireEvent.click(summary)
    await toggled
  })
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
  await open(screen.getByText(/독자·설명 목표/))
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

it('compares the active request with its own deadline and drops a stale warning on retry', async () => {
  const until = Date.UTC(2030, 0, 3, 5, 30) / 1000
  const held = (request_id: string) => ({ request_id, reason: { reason: 'every_slot_held', until, detail: 'private diagnostic' } })
  const row = (id: string, request_id: string, deadline: unknown) => ({
    ...run, subject_id: id, fields: { ...run.fields, run: id, publication: null, workshop: {
      schema: progress.schema, kind: 'waiting', step: 'review', headline: progress.headline, detail: progress.detail,
      delivery: { ...delivery, review: 'pending', upload: 'pending' }, host_request: { request_id, deadline },
    } },
  })
  const request = row('one', 'opaque-1', until)
  const show = (rows: unknown[], waiting = [held('opaque-1')], source = coverage, worker = instance, issue?: Record<string, unknown>) =>
    html`<${AddonWorkshop} epoch=${sessionEpoch.peek()} rows=${rows} coverage=${source}
      instance=${{ ...worker, host_requests: { waiting, issue } }} offer=${workshopOffer(schema)}
      enabled=${true} unavailable=${null} refresh=${refresh} showSettings=${vi.fn()} />`
  const view = render(show([request, row('two', 'opaque-2', until - 100)]))
  const times = () => Array.from(view.container.querySelectorAll('time'), date => date.dateTime)
  const risk = () => view.container.querySelector('[data-risk]')
  const iso = (seconds: number) => new Date(seconds * 1000).toISOString()
  expect(times()).toEqual([iso(until), iso(until)])
  expect(risk()?.querySelector('a')?.getAttribute('href')).toBe('#/models')
  expect(view.container.textContent).not.toContain('private diagnostic')
  const named = { ...instance, configuration: { id: 'gallery', revision: '2' }, package: { exact_outputs: { review: {} } } }
  const limit = { request_id: 'opaque-1', model: { job: 'gallery/review', http_429_observed: true, http_403_observed: true },
    reason: { reason: 'provider_unavailable', until, detail: 'private diagnostic' } }
  view.rerender(show([request], [limit], coverage, named))
  expect(times()).toEqual([iso(until)])
  expect(risk()).toBeNull()
  expect(screen.getByRole('link', { name: /gallery\/review/ }).getAttribute('href')).toBe('#/models?job=gallery%2Freview')
  expect(view.container.textContent).toContain('HTTP 429')
  expect(view.container.textContent).toContain('HTTP 403')
  expect(view.container.textContent).not.toContain('private diagnostic')
  view.rerender(show([request], [limit, limit], coverage, named))
  expect(view.container.textContent).not.toMatch(/HTTP (403|429)/)
  expect(screen.queryByRole('link', { name: /gallery\/review/ })).toBeNull()
  const pair = [request, row('two', 'opaque-2', until - 100)]
  const both = [held('opaque-1'), held('opaque-2')]
  view.rerender(show(pair, both))
  // The second card mounts its details only when the operator expands it.
  const summary = view.container.querySelector<HTMLElement>('.lw-run-summary')!
  await open(summary)
  for (const kind of ['result_delivery_failed', 'exact_record_failed', 'ask_record_failed']) {
    view.rerender(show(pair, both, coverage, instance, { kind, request_id: 'opaque-1' }))
    const failed = view.container.querySelector('.lw-progress')!
    expect(failed.querySelector('time, [data-risk]')).toBeNull()
    const waiting = summary.closest('details')!
    expect(Array.from(waiting.querySelectorAll('time'), t => t.dateTime)).toEqual([iso(until), iso(until - 100)])
    expect(waiting.querySelector('[data-risk] a')?.getAttribute('href')).toBe('#/models')
  }
  for (const issue of [{ kind: 'result_delivery_failed' }, { kind: 'listing_failed' }, { kind: 'unknown', request_id: 'opaque-1' }]) {
    view.rerender(show(pair, both, coverage, instance, issue))
    expect(times()).toEqual([])
    expect(risk()).toBeNull()
  }
  view.rerender(show([row('one', 'opaque-1', until + 10)]))
  expect(times()).toEqual([iso(until), iso(until + 10)])
  expect(risk()).toBeNull()
  view.rerender(show([row('one', 'opaque-1', 'unknown')]))
  expect(times()).toEqual([iso(until)])
  expect(risk()).toBeNull()
  view.rerender(show([row('one', 'opaque-2', until - 10)]))
  expect(times()).toEqual([])
  view.rerender(show([request, row('two', 'opaque-1', until + 10)]))
  expect(times()).toEqual([])
  view.rerender(show([request], [held('opaque-1'), held('opaque-1')]))
  expect(times()).toEqual([])
  view.rerender(show([request], undefined, []))
  expect(times()).toEqual([])
  view.rerender(show([request], undefined, coverage, { ...instance, runtime_presence: 'retained' }))
  expect(times()).toEqual([])
  view.rerender(show([request], []))
  expect(times()).toEqual([])
  expect(post).not.toHaveBeenCalled()
})

it('reads the worker’s consent boundary and the three starting actions without interpreting the opinion', () => {
  const item = { ...progress, kind: 'waiting', ask_id: 'decision', written_reply: 'save_and_pause', can_compare: true,
    delivery: { ...delivery, upload: 'pending' } }
  const record = (workshop: unknown) => ({ ...run, fields: { ...run.fields, publication: null, workshop } })
  const button = (choiceId: string) => ({ choiceId, label: choiceId, description: null })
  const q = { questionId: 'visibility', header: '보관', prompt: '다음 단계', mode: 'single' as const, freeTextHint: null,
    choices: ['private', 'compare', 'public'].map(button) }
  const ask = { declaration_id: 'install-1', title: '그림', ask_id: 'decision', asked_at: 1, keeper: null, context: null, questions: [q] }
  const current = (workshop: unknown) => workshopRuns('studio', [record(workshop)])[0]!
  expect(workshopReply(ask, current(item))).toBe('directions')
  expect(workshopReply(ask, current({ ...item, written_reply: undefined }))).toBeUndefined()
  expect(workshopReply(ask, current({ ...item, can_compare: false }))).toBeUndefined()
  expect(workshopReply(ask, current({ ...item, ask_id: 'stale' }))).toBeUndefined()
  expect(workshopReply({ ...ask, keeper: { name: 'someone', called: true } }, current(item))).toBeUndefined()
  const plans = { recommended: { label: '하늘', approach: '지도를 그린다', move: '경로를 잇는다' },
    alternative: { label: '땅', approach: '착륙점을 찾는다', move: '깃털을 놓는다' }, reason: '각도', choice: null, original_move: '순서대로 넘긴다' }
  const other = { ...item, step: 'intake', ask_id: undefined, plan_id: 'decision', plans,
    original: { run: 'source', attempt: 1, title: '원안' }, brief: { schema: briefSchema, revision, mode: 'propose' },
    delivery: { ...item.delivery, page: false, gate: 'pending', review: 'pending' } }
  const planAsk = { ...ask, questions: [{ ...q, questionId: 'approach', choices: ['recommended', 'alternative'].map(button) }] }
  expect(workshopReply(planAsk, current(other))).toBe('choose')
  expect(current(other).progress.plans?.originalMove).toBe('순서대로 넘긴다')
  expect(current({ ...other, plans: { ...plans, recommended: { ...plans.recommended, move: undefined } } }).progress.askId).toBeUndefined()
  const original = { ...run, subject_id: 'source', fields: { ...run.fields, run: 'source', workshop: { ...progress, comparison_run: 'r1',
    preview: { schema: 'masc.lane.workshop.preview.v1', revision: 'c'.repeat(64) } } } }
  const link = (rows: typeof original[]) => workshopDecisions('install-1', [planAsk], workshopRuns('studio', [record(other), ...rows]))
    .get('decision')?.original?.id
  expect(link([original])).toBe('source')
  const observed = workshopRuns('studio', [record(other), original])
  const bound = (addon_id: string, answer_instance_id: string) =>
    workshopDecisions('install-1', [{ ...planAsk, addon_id, answer_instance_id }], observed, instance)
  expect(bound(instance.addon_id, instance.instance_id).get('decision')?.original?.id).toBe('source')
  expect(bound(instance.addon_id, 'replacement').size).toBe(0)
  expect(bound('other', instance.instance_id).size).toBe(0)
  const feedback = { ...original, fields: { ...original.fields, workshop: { ...progress,
    comparison_run: 'r1', opinion_saved: true } } }
  const linked = workshopDecisions('install-1', [planAsk], workshopRuns('studio', [record(other), feedback]))
    .get('decision')?.original
  expect(linked?.progress.preview).toBeUndefined()
  expect(linked?.progress.opinionSaved).toBe(true)
  expect(linked?.progress.saveAndPause).toBe(false)
  expect(link([original, original])).toBeUndefined()
  expect(link([{ ...original, fields: { ...original.fields, workshop: { ...original.fields.workshop, comparison_run: 'different' } } }])).toBeUndefined()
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

it('identifies the selected request in the editor and sends its run even when the titles match', async () => {
  const earlier = { ...run, subject_id: 'wind-2', observed_at: run.observed_at - 1,
    fields: { ...run.fields, run: 'wind-2' } }
  let sent: { request_id: string } | undefined
  post.mockImplementation(async (url, req) => {
    if (laneAddonActionStatusVars(url, req) !== null) {
      return Response.json(laneAddonActionStatusRelayData({
        ...sent, incarnation: instance.incarnation, state: 'confirmed', result: { run: earlier.subject_id },
      }))
    }
    if (req.method === 'POST') sent = JSON.parse(String(req.body))
    return Response.json({ ...sent, incarnation: instance.incarnation, state: 'confirmed',
      result: { run: run.subject_id } })
  })
  render(mount([run, earlier]))
  await open(screen.getByText(/종료한 작업 1건/))
  const summary = screen.getByText(/작업 번호 · wind-2/).closest('summary')!
  await open(summary)
  const old = within(summary.closest('details')!)
  fireEvent.click(old.getByRole('button', { name: '수정 요청' }))
  const form = within(old.getByRole('region', { name: '수정 요청' }))
  const editor = form.getByRole('textbox', { description: /wind-2/ })
  fireEvent.input(editor, { target: { value: '구름 뒤쪽을 더 밝게' } })
  fireEvent.click(form.getByRole('button', { name: /동의하고 수정 요청/ }))
  await old.findByText(/요청이 반영됐습니다/)
  expect(JSON.parse(String(post.mock.calls[0]![1].body)).action.run).toBe(earlier.subject_id)
  expect(post.mock.calls.some(([url, req]) => laneAddonActionStatusVars(url, req)?.requestId === sent?.request_id)).toBe(true)
  expect(post.mock.calls.filter(([, req]) => req.method === 'POST')).toHaveLength(1)
})

it('keeps draft text but asks again before revising a newer observation', async () => {
  const view = render(mount([run]))
  click(/^수정 요청$/)
  const editor = within(screen.getByRole('region', { name: '수정 요청' })).getByRole('textbox')
  fireEvent.input(editor, { target: { value: '두 번째 그림을 확대해 주세요' } })
  view.rerender(mount([observe(18, ['revise', 'stop'])]))
  expect(screen.getByText(/작업 기록이 바뀌었습니다/)).toBeDefined()
  click(/^작업 중단$/)
  const stop = within(screen.getByRole('region', { name: '작업 중단' }))
  expect((stop.getByRole('textbox') as HTMLTextAreaElement).value).toBe('')
  fireEvent.input(stop.getByRole('textbox'), { target: { value: '다른 내용' } })
  fireEvent.click(stop.getByRole('button', { name: '취소' }))
  expect(screen.queryByRole('button', { name: /비용·제출 동의하고 수정 요청/ })).toBeNull()
  click(/^수정 요청$/)
  expect(screen.getByDisplayValue('두 번째 그림을 확대해 주세요')).toBeDefined()
  expect(post).not.toHaveBeenCalled()
  click(/비용·제출 동의하고 수정 요청/)
  await screen.findByText(/요청이 반영됐습니다/)
  expect(JSON.parse(String(post.mock.calls[0]![1].body)).action).toEqual(
    { kind: followKind, run: 'r1', operation: 'revise', expected_seq: 18, note: '두 번째 그림을 확대해 주세요', confirm: scope })
})

it.each(['offline', 'runtime failure', 'accepted', 'other request', 'other revision', 'other operation', 'negative', 'conflicting refusal', 'queued with result', 'running with result'])(
  'requires fresh consent and only reads after an uncertain revision response (%s)', async problem => {
    post.mockImplementationOnce(async (_url, req) => {
      if (problem === 'offline') return Response.json({}, { status: 503 })
      if (problem === 'runtime failure') return Response.json({ error: 'runtime failed' }, { status: 400 })
      const body = JSON.parse(String(req.body))
      const result = { run: 'r1',
        ...(problem === 'other request' && { request_id: 'different' }),
        ...(problem === 'other revision' && { expected_seq: 18 }),
        ...(problem === 'other operation' && { operation: 'stop' }),
        ...(problem === 'negative' && { success: false }),
        ...(problem === 'conflicting refusal' && { success: true, operation: 'revise', expected_seq: 17 }),
      }
      const state = problem === 'conflicting refusal' ? 'failed_before_effect'
        : problem === 'queued with result' ? 'queued'
        : problem === 'running with result' ? 'running' : 'confirmed'
      return Response.json({ ...body, incarnation: instance.incarnation, state, result },
        { status: problem === 'accepted' ? 202 : 200 })
    })
    const view = render(mount([run]))
    click(/^수정 요청$/)
    const region = within(screen.getByRole('region', { name: '수정 요청' }))
    const submit = region.getByRole('button', { name: /비용·제출 동의하고 수정 요청/ })
    expect((submit as HTMLButtonElement).disabled).toBe(true)
    fireEvent.input(region.getByRole('textbox'), { target: { value: '바람의 방향을 표시' } })
    fireEvent.click(submit)
    fireEvent.click(submit)
    const sent = JSON.parse(String(post.mock.calls[0]![1].body))
    expect(sent.action).toEqual({ kind: followKind, run: 'r1', operation: 'revise', note: '바람의 방향을 표시',
      expected_seq: 17, confirm: scope })
    await waitFor(() => expect(post.mock.calls.some(([url, req]) => laneAddonActionStatusVars(url, req) !== null)).toBe(true))
    expect(post.mock.calls.filter(([, req]) => req.method === 'POST')).toHaveLength(1)
    view.unmount()
    render(mount([observe(18)]))
    expect(screen.queryByRole('button', { name: '수정 요청' })).toBeNull()
    expect(screen.queryByRole('button', { name: '작성한 요청 다시 열기' })).toBeNull()
    click(/^결과만 다시 조회$/)
    await waitFor(() => {
      const last = post.mock.calls.at(-1)
      expect(last ? laneAddonActionStatusVars(last[0], last[1])?.requestId : undefined).toBe(sent.request_id)
    })
    expect(post.mock.calls.filter(([, req]) => req.method === 'POST')).toHaveLength(1)
  })

it('keeps an oversize revision editable and submits only the shortened text', async () => {
  const note = '날개에 바람 표시'
  const row = { ...run, fields: { ...run.fields, workshop: { ...progress,
    controls: { ...controls, note_limit: note.length } } } }
  render(mount([row]))
  click(/^수정 요청$/)
  const form = within(screen.getByRole('region', { name: '수정 요청' }))
  const editor = form.getByRole('textbox') as HTMLTextAreaElement
  const submit = form.getByRole('button', { name: /동의하고 수정 요청/ })
  const pasted = note + '를 추가'
  fireEvent.input(editor, { target: { value: pasted } })
  fireEvent.click(submit)
  expect(editor.value).toBe(pasted)
  expect(post).not.toHaveBeenCalled()
  fireEvent.input(editor, { target: { value: note } })
  fireEvent.click(submit)
  await screen.findByText(/요청이 반영됐습니다/)
  expect(JSON.parse(String(post.mock.calls[0]![1].body)).action.note).toBe(note)
})

it('only looks up a lost outcome and refuses a conflicting refusal until the exact action is confirmed', async () => {
  let submitted: { request_id: string; action: Record<string, unknown> } | undefined
  let confirmed = false
  post.mockImplementation(async (url, req) => {
    if (laneAddonActionStatusVars(url, req) !== null) {
      const state = confirmed ? 'confirmed' : 'failed_before_effect'
      return Response.json(laneAddonActionStatusRelayData({
        ...submitted, incarnation: instance.incarnation, state, result: { run: run.subject_id },
      }))
    }
    if (req.method === 'POST') submitted = JSON.parse(String(req.body))
    return Response.json({ ...submitted, incarnation: instance.incarnation, state: 'outcome_unknown', result: { run: run.subject_id } })
  })
  const view = render(mount([run]))
  click(/^수정 요청$/)
  const text = '첫 장면의 바람 방향을 표시'
  fireEvent.input(within(screen.getByRole('region', { name: '수정 요청' })).getByRole('textbox'), { target: { value: text } })
  click(/비용·제출 동의하고 수정 요청/)
  await waitFor(() => expect(post.mock.calls.some(([url, req]) => laneAddonActionStatusVars(url, req)?.requestId === submitted?.request_id)).toBe(true))
  await open(screen.getByText(/요청 번호와 보낸 내용/))
  expect(screen.getByText(text)).toBeDefined()
  expect(screen.queryByRole('button', { name: '작성한 요청 다시 열기' })).toBeNull()
  view.rerender(mount([observe(18, ['revise', 'stop'])]))
  expect(screen.queryByRole('button', { name: '수정 요청' })).toBeNull()
  click(/^작업 중단$/)
  fireEvent.click(within(screen.getByRole('region', { name: '작업 중단' })).getByRole('button', { name: '취소' }))
  confirmed = true
  click(/^결과만 다시 조회$/)
  await screen.findByRole('button', { name: '수정 요청' })
  const lastCall = post.mock.calls.at(-1)
  expect(lastCall ? laneAddonActionStatusVars(lastCall[0], lastCall[1])?.requestId : undefined).toBe(submitted?.request_id)
  expect(post.mock.calls.filter(([, req]) => req.method === 'POST')).toHaveLength(1)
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

it('keeps feedback without inventing empty production chapters or staff', async () => {
  post.mockImplementationOnce(async () => Response.json({ status: 'confirmed', result: {
    schema: journalSchema, run: 'r1', sequence: 17, attempts: [
      { attempt: 1, rounds: [{ kind: 'gate', ok: false, findings: ['설명이 그림과 겹칩니다'] }], sessions: [] },
      { attempt: 2, rounds: [{ kind: 'gate', ok: true, findings: [] }], sessions: [] },
    ],
  } }))
  render(mount([run]))
  await open(screen.getByText(/담당자별 작업/))
  await open(await screen.findByText(/자동 검사 당시 지적/))
  expect(screen.getByText('설명이 그림과 겹칩니다')).toBeDefined()
  expect(screen.queryByRole('heading', { name: '2차 제작 과정' })).toBeNull()
  expect(screen.queryByText(/담당자와 모델은/)).toBeNull()
  expect(post).toHaveBeenCalledTimes(1)
})

it.each(['unchanged', 'observation first', 'refusal first'])('reopens a refusal with fresh consent, %s', async order => {
  const note = '그림 1에 있던 표시를 그림 2에도 넣어 주세요.'
  const latest = order === 'unchanged' ? run : observe(18)
  let refuse!: () => void
  post.mockImplementationOnce((_url, req) => new Promise<Response>(resolve => {
    refuse = () => resolve(Response.json({
      ...JSON.parse(String(req.body)), incarnation: instance.incarnation, state: 'failed_before_effect',
    }))
  }))
  const view = render(mount([run]))
  click(/^수정 요청$/)
  const editor = () => within(screen.getByRole('region', { name: '수정 요청' })).getByRole('textbox')
  expect(document.activeElement).toBe(editor())
  fireEvent.input(editor(), { target: { value: note } })
  click(/비용·제출 동의하고 수정 요청/)
  await waitFor(() => expect(post).toHaveBeenCalledTimes(1))
  if (order === 'observation first') {
    view.rerender(mount([latest]))
    expect(screen.queryByRole('button', { name: '수정 요청' })).toBeNull()
  }
  await act(async () => { refuse() })
  await screen.findByRole('button', { name: '작성한 요청 다시 열기' })
  if (order === 'refusal first') view.rerender(mount([latest]))
  view.rerender(mount([{ ...run, subject_id: 'other', fields: { ...run.fields, run: 'other' } }]))
  expect(screen.queryByRole('button', { name: '작성한 요청 다시 열기' })).toBeNull()
  view.rerender(mount([latest], false))
  click(/^작성한 요청 다시 열기$/)
  expect(screen.queryByRole('region', { name: '수정 요청' })).toBeNull()
  view.rerender(mount([latest]))
  click(/^작성한 요청 다시 열기$/)
  expect(document.activeElement).toBe(editor())
  expect((editor() as HTMLTextAreaElement).value).toBe(note)
  expect(post).toHaveBeenCalledTimes(1)
  fireEvent.input(editor(), { target: { value: '그림 2의 화살표를 크게' } })
  click(/비용·제출 동의하고 수정 요청/)
  await screen.findByText(/요청이 반영됐습니다/)
  const calls = post.mock.calls.map(([, req]) => JSON.parse(String(req.body)))
  expect(calls).toHaveLength(2)
  expect(calls[1].request_id).not.toBe(calls[0].request_id)
  expect(calls[1].action).toEqual({ ...calls[0].action, expected_seq: latest.fields.workshop.controls.sequence,
    note: '그림 2의 화살표를 크게' })
})

it('keeps original feedback private until opened and rejects another attempt under the same title', async () => {
  const note = '<b>이번엔 새가 되어 조종해 보면 어떨까요?</b>'
  const target = { epoch: sessionEpoch.peek(), instance, offer: workshopOffer(schema), refresh }
  const opinion = (n: number) => html`<${WorkshopJournal} target=${target} run="source" sequence=${17} opinionForAttempt=${n} />`
  const attempt = (n: number, opinion: string) => ({ attempt: n, opinion, rounds: [], sessions: [] })
  for (let i = 0; i < 2; i++) post.mockImplementationOnce(async () => Response.json({ status: 'confirmed', result: {
    schema: journalSchema, run: 'source', sequence: 17,
    attempts: [attempt(1, '이전 의견'), { ...attempt(2, note), suggestion: '제작 메모' }],
  } }))
  const view = render(opinion(2))
  const toggle = () => open(screen.getByText('원안에 남긴 의견'))
  expect(post).not.toHaveBeenCalled()
  await toggle()
  expect((await screen.findByText(note)).querySelector('b')).toBeNull()
  expect(screen.queryByText('이전 의견')).toBeNull()
  expect(screen.queryByText('제작 메모')).toBeNull()
  await toggle()
  expect(screen.queryByText(note)).toBeNull()
  view.rerender(opinion(1))
  await toggle()
  await screen.findByRole('alert')
  expect(screen.queryByText(note)).toBeNull()
  expect(screen.queryByText('이전 의견')).toBeNull()
  expect(post).toHaveBeenCalledTimes(2)
})

it('shows a saved opinion only inside its journal and reopens choices without commissioning', async () => {
  const opinion = '<b>새로운 첫 장면은 없을까요?</b>'
  post.mockImplementationOnce(async () => Response.json({ status: 'confirmed', result: {
    schema: journalSchema, run: 'r1', sequence: 17, attempts: [{ attempt: 1, opinion, rounds: [], sessions: [] }],
  } }))
  const saved = { ...progress, written_reply: 'save_and_pause', opinion_saved: true, can_compare: true, controls: { ...controls, operations: ['reopen'] } }
  render(mount([{ ...run, fields: { ...run.fields, workshop: saved } }]))
  expect(screen.queryByText(opinion)).toBeNull()
  await open(screen.getByText(/남긴 의견 · 담당자별 작업/))
  const words = await screen.findByText(opinion)
  expect(words.querySelector('b')).toBeNull()
  click(/다른 방향·공개 여부 선택/)
  expect(post).toHaveBeenCalledTimes(1)
  click(/^선택지 열기$/)
  await waitFor(() => expect(post).toHaveBeenCalledTimes(2))
  const action = JSON.parse(String(post.mock.calls[1]![1].body)).action
  expect(action).toEqual({ kind: followKind, operation: 'reopen', run: 'r1', expected_seq: 17, confirm: 'confirm_action' })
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
  await open(screen.getByText(/수정 제안 · 담당자별 작업/))
  await screen.findByText(change)
  click(/^제안으로 수정 요청 쓰기$/)
  click(/비용·제출 동의하고 수정 요청/)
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
  await open(screen.getByText(/수정 제안 · 담당자별 작업/))
  await screen.findByText(change)
  expect(screen.getByText(/지난 수정 제안 · 지난 제안/)).toBeDefined()
  expect(screen.queryByRole('heading', { name: '2차 제작 과정' })).toBeNull()
  click(/^제안으로 수정 요청 쓰기$/)
  const editor = within(screen.getByRole('region', { name: title })).getByRole('textbox') as HTMLTextAreaElement
  expect(editor.value).toBe(change)
  fireEvent.input(editor, { target: { value: '직접 다듬은 제안' } })
  click(/^작성 중인 요청으로 이동$/)
  expect(editor.value).toBe('직접 다듬은 제안')
  expect(document.activeElement).toBe(editor)
  fireEvent.input(editor, { target: { value: '' } })
  click(/^제안으로 수정 요청 쓰기$/)
  expect(editor.value).toBe(change)
  fireEvent.click(within(screen.getByRole('region', { name: title })).getByRole('button', { name: '취소' }))
  expect(document.activeElement).toBe(screen.getByRole('button', { name: title }))
  expect(post).toHaveBeenCalledTimes(1)
})

it('keeps the edited suggestion through new observations and accepts a new attempt separately', async () => {
  const original = '제목을 한 줄로'
  const next = '각 장면에 번호 붙이기'
  for (const [sequence, attempt, suggestion] of [[17, 1, original], [18, 1, original], [19, 2, next]] as const) {
    post.mockImplementationOnce(async () => Response.json({ status: 'confirmed', result: {
      schema: journalSchema, run: run.subject_id, sequence, attempts: [{ attempt, suggestion, rounds: [], sessions: [] }],
    } }))
  }
  const view = render(mount([run]))
  await open(screen.getByText(/담당자별 작업/))
  await screen.findByText(original)
  click(/^제안으로 수정 요청 쓰기$/)
  const draft = () => within(screen.getByRole('region', { name: '수정 요청' })).getByRole('textbox') as HTMLTextAreaElement
  const edited = '제목을 조금 더 짧게'
  fireEvent.input(draft(), { target: { value: edited } })
  view.rerender(mount([observe(18)]))
  fireEvent.click(await screen.findByRole('button', { name: '작성 중인 요청으로 이동' }))
  expect(draft().value).toBe(edited)
  view.rerender(mount([observe(19)]))
  await screen.findByText(next)
  click(/^제안으로 수정 요청 쓰기$/)
  expect(draft().value).toBe(edited + '\n' + next)
  expect(post.mock.calls.every(([, init]) => JSON.parse(String(init.body)).arguments.tool === 'workshop_journal_v1')).toBe(true)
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
  await open(screen.getByText(/담당자별 작업/))
  await screen.findByText(answer)
  expect(screen.getByText(/담당자와 모델은/)).toBeDefined()
  expect(screen.getByText('바람은 어디에서 불까요?')).toBeDefined()
  expect(screen.getByText(/같은 모델이 보고/)).toBeDefined()
  click(/^수정 요청$/)
  const draft = within(screen.getByRole('region', { name: '수정 요청' })).getByRole('textbox')
  const first = '도입부 설명을 아래에 두세요.'
  fireEvent.input(draft, { target: { value: first } })
  click(/이 지점으로 수정 요청 쓰기/)
  const region = within(screen.getByRole('region', { name: '수정 요청' }))
  const combined = (region.getByRole('textbox') as HTMLTextAreaElement).value
  expect(combined).toContain(first)
  expect(combined).toContain('시작점')
  click(/^작성 중인 요청으로 이동$/)
  expect((region.getByRole('textbox') as HTMLTextAreaElement).value).toBe(combined)
  expect(post).toHaveBeenCalledTimes(1)
  fireEvent.click(region.getByRole('button', { name: '취소' }))
  const query = JSON.parse(String(post.mock.calls[0]![1].body))
  expect(query.arguments).toEqual({ tool: 'workshop_journal_v1', arguments: { operation: 'inspect', run: 'r1', expected_seq: 17 } })
  v.rerender(mount([{ ...run, fields: { ...run.fields, workshop: { ...progress,
    journal: { ...progress.journal, sequence: 18 }, controls: { ...controls, sequence: 18 } } } }]))
  const alert = await screen.findByRole('alert')
  const reloadBtn = screen.getByRole('button', { name: '진행 상황 다시 읽기' })
  expect(alert.contains(reloadBtn)).toBe(false)
  expect(screen.queryByText(answer)).toBeNull()
})

it('exposes keyboard-focusable .lw-findings list with accessible label in WorkshopJournal', async () => {
  post.mockImplementationOnce(async () => Response.json({ status: 'confirmed', result: {
    schema: journalSchema, run: 'r1', sequence: 17,
    attempts: [{
      attempt: 1,
      rounds: [{ kind: 'review', ok: false, findings: ['첫 문장의 주어와 서술어가 어긋납니다.'] }],
      sessions: [],
    }],
  } }))
  const target = { epoch: sessionEpoch.peek(), instance, offer: workshopOffer(schema), refresh }
  render(html`<${WorkshopJournal} target=${target} run="r1" sequence=${17} />`)
  await open(screen.getByText(/담당자별 작업/))
  const findingText = await screen.findByText('첫 문장의 주어와 서술어가 어긋납니다.')
  const list = findingText.closest<HTMLOListElement>('ol.lw-findings')
  expect(list).not.toBeNull()
  expect(list?.tabIndex).toBe(0)
  expect(list?.getAttribute('aria-label')).toBe('1단계 검수 지적 목록')
})
