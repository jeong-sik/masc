// @vitest-environment jsdom

import { afterEach, expect, it, vi } from 'vitest'
import { checkSteps, type AnswerTo, type CheckedStep } from './check-steps'

const steps: readonly CheckedStep[] = ['sol', 'glm-5.4', 'opus'].map((model, step) => ({
  body: { service: 'made-up', model, accounts: ['a'] },
  place: { kind: 'order', name: 'main', step },
}))

/** Answers with the events, and with none of them ended early. */
const stream = (...events: readonly unknown[]) => vi.fn<typeof fetch>(async () => new Response(
  events.map((data) => `event: step\ndata: ${JSON.stringify(data)}\n\n`).join(''),
  { headers: { 'Content-Type': 'text/event-stream' } },
))

async function ask(fetchImpl: typeof fetch) {
  const answers: AnswerTo[] = []
  const end = await checkSteps(steps, { signal: new AbortController().signal, fetchImpl, onAnswer: (answer) => answers.push(answer) })
  return { answers, end }
}

afterEach(() => vi.restoreAllMocks())

it('puts each answer at its step, whatever order they come in', async () => {
  const fetchImpl = stream(
    { step: 2, account: null, answered: false, refusals: [{ code: 'nobody_answers' }] },
    { step: 0, account: 'a', answered: true, model: null, seconds: 1.8 },
    { step: 1, account: 'a', answered: false, code: 'provider_overloaded', message: 'try later', detail: null },
  )
  const { answers, end } = await ask(fetchImpl)

  expect(end).toEqual({ kind: 'over' })
  expect(answers).toEqual([
    { at: 2, answer: { kind: 'unasked', refusals: [{ code: 'nobody_answers', place: { kind: 'order', name: 'main', step: 2 } }] } },
    { at: 0, answer: { kind: 'answered', account: 'a', model: null, seconds: 1.8 } },
    { at: 1, answer: { kind: 'silent', account: 'a', why: null, message: 'try later', detail: null } },
  ])
  expect(JSON.parse(String(fetchImpl.mock.calls[0]?.[1]?.body))).toEqual({ steps: steps.map((step) => step.body) })
})

it('says it was cut off when a step was left without an answer it can read', async () => {
  const { answers, end } = await ask(stream(
    { step: 0, account: 'a', answered: true, model: 'sol', seconds: 0.4 },
    { step: 1, account: 'a', answered: false, code: 'timed_out', message: 'no answer in time', detail: null },
    { step: 2, account: 'a', answered: true },
  ))

  expect(answers.map(({ at }) => at)).toEqual([0, 1])
  expect(end).toEqual({ kind: 'cut_off', message: '' })
})

it('gives the reason of a request that was turned down', async () => {
  const refused = vi.fn<typeof fetch>(async () => new Response(JSON.stringify({ error: 'steps: at least one' }), { status: 400 }))
  expect((await ask(refused)).end).toEqual({ kind: 'cut_off', message: 'steps: at least one' })
})
