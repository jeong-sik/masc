import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { AddonWorkshop } from './addon-workshop'
import { briefSchema, journalSchema, replanKind, replanSchema, replanScope } from './addon-workshop-contract'
import { workshopOffer } from './addon-workshop-model'
import { controls, coverage, delivery, instance, options, progress, revision, run, schema } from './addon-workshop.test-fixture'

const saved = '두 가지를 같이 해 보면 어떨까요?'
const edited = '직접 만든 그림자로 광원의 위치를 추리하고 싶어요.'
const replan = { schema: replanSchema, scope: replanScope, sequence: controls.sequence }
const paused = {
  schema: progress.schema, headline: '기획안에 의견을 남겼어요', detail: '선택 보류', kind: 'waiting', step: 'intake',
  brief: { schema: briefSchema, revision, mode: 'propose' },
  plans: { recommended: { label: '광원', approach: '빛을 옮긴다' },
    alternative: { label: '그림자', approach: '방향을 추리한다' }, reason: '같은 단서', choice: null },
  delivery: { ...delivery, upload: 'pending', page: false, gate: 'pending', review: 'pending' },
  written_reply: 'save_and_pause', opinion_saved: true, replan,
  controls: { ...controls, operations: ['show_plans', 'stop'] },
}

const refresh = vi.fn()
function workshop(changes: Record<string, unknown> = {}, enabled = true, version = revision, siblingAt?: number, more: readonly unknown[] = []) {
  const item = { ...run, fields: { ...run.fields, stage: 'planning', publication: null, workshop: { ...paused, ...changes } } }
  const catalog = { ...options, fields: { catalog: { ...options.fields.catalog, revision: version } } }
  const sibling = { ...item, observed_at: siblingAt, subject_id: 'other', fields: { ...item.fields, run: 'other', topic: '다른 작업의 질문' } }
  return html`<${AddonWorkshop} epoch=${sessionEpoch.peek()} instance=${instance} rows=${[catalog, item, ...(siblingAt ? [sibling] : []), ...more]}
    coverage=${coverage} enabled=${enabled} unavailable=${null} offer=${workshopOffer(schema)}
    refresh=${refresh} showSettings=${vi.fn()} />`
}

interface Call { url: string; tool: string; args: Record<string, unknown> }
let calls: Call[] = []
const result = (data: Record<string, unknown>, status = 'confirmed') => Response.json({ status, result: data })
const opinion = (sequence = controls.sequence) => result({ schema: journalSchema, sequence, run: 'r1', opinion: saved })
const confirmation = ({ run, expected_seq, request_id }: Call['args'], status = 'confirmed') =>
  result({ schema: replanSchema, run, expected_seq, request_id, stage: 'brief' }, status)
function server(answer: (call: Call) => Response | Promise<Response>) {
  vi.stubGlobal('fetch', async (url: string, init: RequestInit) => {
    const req = JSON.parse(String(init.body))
    const call = { url: String(url), tool: req.arguments?.tool, args: req.arguments?.arguments ?? req.action }
    calls.push(call)
    return answer(call)
  })
}
const label = '이 의견으로 다시 기획'
const confirm = '기획 비용에 동의하고 두 안 요청'
const button = (name: string) => screen.getByRole<HTMLButtonElement>('button', { name })
const open = () => fireEvent.click(button(label))
const editor = () => screen.findByRole<HTMLTextAreaElement>('textbox', { name: '기획 담당자에게 전할 의견' })

beforeEach(() => {
  resetAuthStateForTests()
  bumpSessionEpoch()
  authSession.value = makeSignedInSession()
  calls = []
  server(({ args }) => args.operation === 'plan_opinion' ? opinion() : confirmation(args))
})
afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})

it('edits the stored opinion privately and makes exactly one separately priced planning request', async () => {
  const view = render(workshop())
  expect(calls).toHaveLength(0)
  expect(screen.queryByDisplayValue(saved)).toBeNull()
  open()
  const input = await editor()
  expect(input.value).toBe(saved)
  expect(calls).toEqual([{ url: '/api/v1/lane-addons/operator', tool: 'workshop_journal_v1',
    args: { operation: 'plan_opinion', run: 'r1', expected_seq: 17 } }])
  expect(screen.getByText(/외부 모델에 보내/)).toBeDefined()
  expect(screen.getByText(/직접 고른 뒤에만/)).toBeDefined()
  for (const bad of ['   ', '가'.repeat(201)]) {
    fireEvent.input(input, { target: { value: bad } })
    expect(button(confirm).disabled).toBe(true)
  }
  fireEvent.input(input, { target: { value: edited } })
  view.rerender(workshop({ detail: '주기적 관측' }))
  expect((await editor()).value).toBe(edited)
  expect(calls).toHaveLength(1)
  const commit = button(confirm)
  fireEvent.click(commit)
  fireEvent.click(commit)
  await screen.findByText(/요청이 반영됐습니다/)
  expect(calls).toHaveLength(2)
  expect(calls[1]).toEqual({ url: '/api/v1/lane-addons/operator', tool: replanKind,
    args: { operation: 'request', request_id: expect.any(String), run: 'r1', expected_seq: 17, confirm: replanScope, note: edited } })
  expect(JSON.stringify(calls)).not.toContain(saved)
})

it('cancels without saving or spending and keeps free reopening on the existing path', async () => {
  render(workshop())
  open()
  fireEvent.input(await editor(), { target: { value: edited } })
  fireEvent.click(button('취소'))
  expect(calls).toHaveLength(1)
  open()
  expect((await editor()).value).toBe(saved)
  fireEvent.click(button('취소'))
  fireEvent.click(button('기획안 다시 열기'))
  expect(calls).toHaveLength(2)
  fireEvent.click(button('기획안 열기'))
  await waitFor(() => expect(calls).toHaveLength(3))
  expect(calls[2]?.args).toEqual({ kind: 'workshop_followup_v1', operation: 'show_plans',
    run: 'r1', confirm: 'confirm_action', expected_seq: 17 })
})

it('keeps the active editor mounted as a sibling becomes the newest run', async () => {
  const view = render(workshop({}, true, revision, 1))
  open()
  const input = await editor()
  input.focus()
  fireEvent.input(input, { target: { value: edited } })
  view.rerender(workshop({}, true, revision, 80))
  expect(await editor()).toBe(input)
  expect(document.activeElement).toBe(input)
  expect(input.value).toBe(edited)
  expect(calls).toHaveLength(1)
  fireEvent.click(button('취소'))
  expect(screen.getByText('다른 작업의 질문').closest('.lw-topic')).toBeTruthy()
})

it('keeps the active editor in the list of own pages as its page leaves the chosen state', async () => {
  const pages = (work: string) => [{ kind: 'value', lane_id: 'studio/shelf', observed_at: 60, fields: { shelf: {
    schema: 'masc.lane.workshop.shelf.v1', space: '@studio', items: [
      { run: 'r1', title: '그림자', published: false, work },
      { run: 'r2', title: '무지개', published: false, work: 'paused' }] } } }]
  const view = render(workshop({}, true, revision, undefined, pages('paused')))
  fireEvent.click(button('내 페이지'))
  fireEvent.click(screen.getByRole('button', { name: /^보류/ }))
  fireEvent.click(screen.getByText('작업 기록'))
  await waitFor(() => button(label))
  open()
  const input = await editor()
  fireEvent.input(input, { target: { value: edited } })
  view.rerender(workshop({}, true, revision, undefined, pages('making')))
  expect(await editor()).toBe(input)
  expect(input.value).toBe(edited)
  fireEvent.click(button('취소'))
  await waitFor(() => expect(screen.queryByText('그림자', { selector: 'strong' })).toBeNull())
  expect(screen.getByText('무지개', { selector: 'strong' })).toBeTruthy()
})

it('allows restoring an edit on an explicit HTTP refusal before dispatch', async () => {
  server(({ args }) => args.operation === 'plan_opinion' ? opinion()
    : Response.json({ error: 'operator request refused' }, { status: 400 }))
  render(workshop())
  open()
  fireEvent.input(await editor(), { target: { value: edited } })
  fireEvent.click(button(confirm))
  fireEvent.click(await screen.findByRole('button', { name: '작성한 요청 다시 열기' }))
  expect((await editor()).value).toBe(edited)
  expect(calls.map(c => c.args.operation)).toEqual(['plan_opinion', 'request'])
})

it.each([202, 409])('keeps HTTP %i ambiguous and never allows a second submission from its receipt', async status => {
  server(({ args }) => args.operation === 'plan_opinion' ? opinion()
    : args.operation !== 'request' ? confirmation(args, 'outcome_unknown')
      : status === 409 ? Response.json({ error: 'operator outcome unknown' }, { status })
      : Response.json({ status: 'confirmed', result: {
          schema: replanSchema, run: args.run, request_id: args.request_id, expected_seq: args.expected_seq, stage: 'brief',
        } }, { status }))
  render(workshop())
  open()
  await editor()
  fireEvent.click(button(confirm))
  await screen.findByText(/처리 결과가 불확실합니다/)
  expect(screen.queryByRole('button', { name: '작성한 요청 다시 열기' })).toBeNull()
  expect(calls.filter(c => c.args.operation === 'request')).toHaveLength(1)
})

it('never sends the old opinion after an advance or a stale private read', async () => {
  const view = render(workshop())
  open()
  await editor()
  view.rerender(workshop({ controls: { ...paused.controls, sequence: 18 }, replan: { ...replan, sequence: 18 } }))
  expect(screen.queryByRole('button', { name: confirm })).toBeNull()
  open()
  await screen.findByRole('alert')
  expect(screen.queryByDisplayValue(saved)).toBeNull()
  expect(calls.map(c => c.args.operation)).toEqual(['plan_opinion', 'plan_opinion'])
})

it('discards a private response after cancellation and revocation of administrator access', async () => {
  let answer!: () => void
  server(() => new Promise<Response>(resolve => { answer = () => resolve(opinion()) }))
  const view = render(workshop())
  open()
  await waitFor(() => expect(calls).toHaveLength(1))
  fireEvent.click(button('취소'))
  await act(async () => answer())
  expect(screen.queryByDisplayValue(saved)).toBeNull()
  open()
  await waitFor(() => expect(calls).toHaveLength(2))
  await act(async () => { authSession.value = makeSignedInSession({ role: 'worker' }); answer() })
  view.rerender(workshop())
  expect(screen.queryByDisplayValue(saved)).toBeNull()
  expect(screen.queryByRole('button', { name: label })).toBeNull()
  expect(calls.every(c => c.args.operation === 'plan_opinion')).toBe(true)
})

it('looks up the same receipt if a successful response never finishes sending its body', async () => {
  const stalled = Response.json({})
  const reading = vi.spyOn(stalled, 'text').mockImplementation(() => new Promise<never>(() => {}))
  server(({ args }) => args.operation === 'plan_opinion' ? opinion()
    : args.operation === 'request' ? stalled : confirmation(args))
  render(workshop())
  open()
  await editor()
  vi.useFakeTimers()
  try {
    fireEvent.click(button(confirm))
    await act(async () => { await vi.advanceTimersByTimeAsync(DEFAULT_POST_TIMEOUT_MS - 1) })
    expect(reading).toHaveBeenCalledTimes(1)
    expect(calls.map(c => c.args.operation)).toEqual(['plan_opinion', 'request'])
    await act(async () => { await vi.advanceTimersByTimeAsync(1) })
  } finally {
    vi.useRealTimers()
  }
  await screen.findByText(/요청이 반영됐습니다/)
  expect(calls).toHaveLength(3)
  expect(calls[2]!.args).toEqual({ operation: 'receipt', request_id: calls[1]!.args.request_id, run: 'r1', expected_seq: 17 })
})

it('recovers an uncertain outcome by its private receipt without sending the note again', async () => {
  let found = false
  server(({ args }) => {
    if (args.operation === 'plan_opinion') return opinion()
    if (args.operation === 'request') return confirmation({ ...args, request_id: 'wrong' })
    return confirmation(args, found ? 'confirmed' : 'outcome_unknown')
  })
  render(workshop())
  open()
  await editor()
  fireEvent.click(button(confirm))
  await screen.findByText(/처리 결과가 불확실합니다/)
  expect(screen.queryByRole('button', { name: label })).toBeNull()
  found = true
  fireEvent.click(button('결과만 다시 조회'))
  await screen.findByText(/요청이 반영됐습니다/)
  expect(calls.filter(c => c.args.operation === 'request')).toHaveLength(1)
  expect(calls.length).toBeGreaterThanOrEqual(3)
  for (const call of calls.slice(2)) expect(call).toEqual({ url: '/api/v1/lane-addons/operator', tool: replanKind,
    args: { operation: 'receipt', request_id: calls[1]!.args.request_id, run: 'r1', expected_seq: 17 } })
})

it('does not restore a paid request when the refusal also reports the successful brief stage', async () => {
  server(({ args }) => args.operation === 'plan_opinion' ? opinion()
    : confirmation(args, args.operation === 'request' ? 'failed_before_effect' : 'outcome_unknown'))
  render(workshop())
  open()
  await editor()
  fireEvent.click(button(confirm))
  await screen.findByText(/처리 결과가 불확실합니다/)
  expect(screen.queryByRole('button', { name: '작성한 요청 다시 열기' })).toBeNull()
  expect(calls.filter(c => c.args.operation === 'request')).toHaveLength(1)
  expect(calls[2]!.args).toMatchObject({ operation: 'receipt', request_id: calls[1]!.args.request_id })
})

it('restores only the rejected draft for the same run and asks for fresh consent', async () => {
  server(({ args }) => args.operation === 'plan_opinion' ? opinion()
    : result({ schema: replanSchema, request_id: args.request_id, run: args.run, expected_seq: args.expected_seq,
        refused: 'scope_changed' }, 'failed_before_effect'))
  render(workshop())
  open()
  fireEvent.input(await editor(), { target: { value: edited } })
  fireEvent.click(button(confirm))
  fireEvent.click(await screen.findByRole('button', { name: '작성한 요청 다시 열기' }))
  expect((await editor()).value).toBe(edited)
  expect(button(confirm).disabled).toBe(false)
  expect(calls).toHaveLength(2)
})

it('requires the current planning capability and a matching paused proposal', () => {
  const view = render(workshop())
  for (const changed of [
    { replan: undefined }, { replan: { ...replan, sequence: 16 } }, { replan: { ...replan, scope: 'external_review_and_submit' } },
    { plan_id: 'live' }, { ask_id: 'other' }, { opinion_saved: false }, { written_reply: null },
    { plans: { ...paused.plans, choice: 'alternative' } }, { brief: { ...paused.brief, mode: 'delegate' } },
    { controls: { ...paused.controls, in_conversation: true } }, { kind: 'blocked' }, { step: 'result' },
  ]) {
    view.rerender(workshop(changed))
    expect(screen.queryByRole('button', { name: label })).toBeNull()
  }
  view.rerender(workshop({}, true, 'a'.repeat(64)))
  expect(screen.queryByRole('button', { name: label })).toBeNull()
  expect(button('기획안 다시 열기').disabled).toBe(false)
  view.rerender(workshop({}, false))
  expect(button(label).disabled).toBe(true)
  expect(calls).toHaveLength(0)
})
