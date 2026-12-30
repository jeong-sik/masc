// @vitest-environment jsdom

import { afterEach, expect, it, vi } from 'vitest'
import { checkSteps, type AnswerTo, type CheckedStep } from './check-steps'

const steps: readonly CheckedStep[] = ['sol', 'glm-5.4', 'opus'].map((model, step) => ({
  firstAccount: 'a',
  body: { service: 'made-up', model, accounts: ['a'] },
  place: { kind: 'order', name: 'main', step },
}))

const revision = 'b'.repeat(64)
const good = { step: 0, account: 'a', answered: true, usable: true, model: null, seconds: 1.8 }

type Sent = { readonly check_id: string; readonly expected_revision: string }
const streamWith = (answer: (sent: Sent) => readonly string[], status = 200) =>
  vi.fn<typeof fetch>(async (_, init) => {
    const sent = JSON.parse(String(init?.body)) as Sent
    const body = answer(sent).map((data) => `event: step\ndata: ${data}\n\n`).join('')
    return new Response(body, { status, headers: { 'Content-Type': 'text/event-stream' } })
  })

const stream = (...events: readonly Record<string, unknown>[]) =>
  streamWith((sent) => events.map((event) => JSON.stringify({
    check_id: sent.check_id, source_revision: sent.expected_revision, ...event,
  })))

async function ask(fetchImpl: typeof fetch) {
  const answers: AnswerTo[] = []
  const end = await checkSteps(steps, { revision, signal: new AbortController().signal, fetchImpl, onAnswer: (answer) => answers.push(answer) })
  return { answers, end }
}

afterEach(() => vi.restoreAllMocks())

it('puts each answer at its step, whatever order they come in', async () => {
  const fetchImpl = stream(
    { step: 2, account: null, answered: false, usable: false, refusals: [{ code: 'nobody_answers' }] },
    good,
    { step: 1, account: 'a', answered: false, usable: false, code: 'provider_overloaded', message: 'try later', detail: null },
  )
  const { answers, end } = await ask(fetchImpl)

  expect(end).toEqual({ kind: 'over' })
  expect(answers).toEqual([
    { at: 2, answer: { kind: 'unasked', refusals: [{ code: 'nobody_answers', place: { kind: 'order', name: 'main', step: 2 } }] } },
    { at: 0, answer: { kind: 'answered', account: 'a', model: null, seconds: 1.8 } },
    { at: 1, answer: { kind: 'silent', account: 'a', why: null, message: 'try later', detail: null } },
  ])
  expect(JSON.parse(String(fetchImpl.mock.calls[0]?.[1]?.body))).toEqual({
    check_id: expect.stringMatching(/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/),
    expected_revision: revision,
    steps: steps.map((step) => step.body),
  })
})

it('says it was cut off when a step was left without an answer it can read', async () => {
  const { answers, end } = await ask(stream(
    { step: 0, account: 'a', answered: true, usable: true, model: 'sol', seconds: 0.4 },
    { step: 1, account: 'a', answered: false, usable: false, code: 'timed_out', message: 'no answer in time', detail: null },
    { step: 2, account: 'a', answered: true },
  ))

  expect(answers.map(({ at }) => at)).toEqual([0, 1])
  expect(end).toEqual({ kind: 'cut_off' })
})

it('leaves a step open after a different check, account, file, malformed or contradictory answer', async () => {
  const { answers, end } = await ask(stream(
    { ...good, check_id: '019a0000-0000-7000-8000-000000000001' },
    { ...good, check_id: undefined }, { ...good, source_revision: 'a'.repeat(64) },
    { ...good, account: 'another' }, { ...good, account: '' }, { ...good, usable: false },
    { ...good, usable: undefined }, { ...good, refusals: [] }, { ...good, error: 'failed' },
    { ...good, code: 'timed_out' }, { ...good, seconds: -1 }, { ...good, model: 7 },
    { ...good, step: 1.5 }, { ...good, step: -1 },
    { ...good, step: 1, answered: false, code: 'denied', message: 'no', detail: null },
    { step: 2, account: null, answered: false, usable: false, refusals: [] },
  ))
  expect(answers).toEqual([])
  expect(end.kind).toBe('cut_off')
})

it('keeps a step pending through duplicate fields, overflow and a stale answer until its own reply arrives', async () => {
  const { answers } = await ask(streamWith(({ check_id, expected_revision }) => {
    const data = JSON.stringify({ ...good, check_id, source_revision: expected_revision })
    return [
      data.replace('"account":', '"account":"different","account":'),
      data.replace('"seconds":1.8', '"seconds":1e999'),
      data.replace('"account":"a"', '"account":"b"'),
      data.replace('"seconds":1.8', '"seconds":2.4'),
      data,
    ]
  }))
  expect(answers).toEqual([{ at: 0, answer: { kind: 'answered', account: 'a', model: null, seconds: 2.4 } }])
})

it('uses a different check ID for the next press on the same settings', async () => {
  const fetchImpl = stream(good)
  await ask(fetchImpl)
  await ask(fetchImpl)
  const ids = fetchImpl.mock.calls.map(([, init]) => (JSON.parse(String(init?.body)) as Sent).check_id)
  expect(new Set(ids).size).toBe(2)
})

it('does not send after cancellation or when it cannot identify this attempt', async () => {
  const fetchImpl = stream(good)
  const controller = new AbortController()
  controller.abort()
  expect(await checkSteps(steps, { revision, fetchImpl, onAnswer: vi.fn(), signal: controller.signal })).toEqual({ kind: 'stopped' })
  vi.spyOn(crypto, 'getRandomValues').mockImplementationOnce(() => { throw new Error('unavailable') })
  expect((await ask(fetchImpl)).end.kind).toBe('not_asked')
  expect(fetchImpl).not.toHaveBeenCalled()
})

it('does not infer that the model was never called from an unreadable response or a gateway error', async () => {
  for (const status of [200, 408, 502]) {
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response('{}', { status }))
    expect((await ask(fetchImpl)).end.kind).toBe('cut_off')
    expect(fetchImpl).toHaveBeenCalledTimes(1)
  }
  const partial = streamWith(({ check_id, expected_revision }) =>
    [JSON.stringify({ ...good, check_id, source_revision: expected_revision })], 206)
  expect(await ask(partial)).toEqual({ answers: [], end: { kind: 'cut_off' } })
})

it('gives the reason of a request that was turned down', async () => {
  const refused = vi.fn<typeof fetch>(async () => new Response(JSON.stringify({ error: 'steps: at least one' }), { status: 400 }))
  expect((await ask(refused)).end).toEqual({ kind: 'not_asked', message: 'steps: at least one' })
})
