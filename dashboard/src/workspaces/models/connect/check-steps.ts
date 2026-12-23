/**
 * Whether an answer comes: `POST /api/v1/runtime/models/check` puts one short question to one account of each step.
 *
 * The answers are `step` events of an SSE stream, one a step, in the order they come and not in that of the steps.
 * It uses up the allowance of the account, so it is asked when a person presses for it, or has just connected.
 */

import { isRecord } from '../../../lib/type-guards'
import type { StepBody } from '../changes'
import { readRefusals, type Refusal, type RefusedPlace } from '../refusals'
import { postStream, type StreamOptions } from './post-stream'

/** Why no answer came, as `masc runtime-verify` names it: those that have words of their own here. */
const SILENCES = [
  'client_not_started',
  'client_not_authenticated',
  'provider_auth_refused',
  'missing_credential',
  'invalid_credential',
  'key_refused',
  'quota_exhausted',
  'rate_limited',
  'model_not_found',
  'provider_unreachable',
  'timed_out',
  'tool_not_called',
  'tool_result_not_consumed',
  'check_not_started',
] as const

export type Silence = (typeof SILENCES)[number]

export interface CheckedStep {
  /** The step whole, as the answer clears the mark of the step it is. With `accounts` naming one, that one is asked. */
  readonly body: StepBody
  /** Where the step stands, or would stand. The server's refusal of a step does not say it. */
  readonly place: RefusedPlace
}

export type StepAnswer =
  /** `model` is what the service says answered, or `null` when it does not say. */
  | { readonly kind: 'answered'; readonly account: string; readonly model: string | null; readonly seconds: number }
  /** `why` is `null` for a reason that has no words here. The sentence of the server is said then. */
  | { readonly kind: 'silent'; readonly account: string; readonly why: Silence | null; readonly message: string; readonly detail: string | null }
  /** It cannot be asked. A save of the step would be refused for the same reasons. */
  | { readonly kind: 'unasked'; readonly refusals: readonly Refusal[] }

export interface AnswerTo {
  /** The number of the step in the request. */
  readonly at: number
  readonly answer: StepAnswer
}

export type CheckEnd =
  | { readonly kind: 'over' }
  /** Whoever asked stopped waiting. */
  | { readonly kind: 'stopped' }
  /** The server asked none of them. */
  | { readonly kind: 'not_asked'; readonly message: string }
  /** The steps that have no answer yet get none, though they may have been asked. */
  | { readonly kind: 'cut_off' }

const isSilence = (code: string): code is Silence => (SILENCES as readonly string[]).includes(code)

function readAnswer(raw: Readonly<Record<string, unknown>>, place: RefusedPlace): StepAnswer | null {
  const { account, answered, model, seconds, code, message, detail, refusals } = raw
  if (typeof account !== 'string') {
    if (!Array.isArray(refusals)) return null
    const placed = refusals.map((refusal: unknown) => (isRecord(refusal) ? { ...refusal, ...placeBody(place) } : refusal))
    return { kind: 'unasked', refusals: readRefusals({ refusals: placed }, '') }
  }
  if (answered === true) {
    return typeof seconds === 'number' ? { kind: 'answered', account, model: typeof model === 'string' ? model : null, seconds } : null
  }
  if (answered !== false || typeof code !== 'string' || typeof message !== 'string') return null
  return { kind: 'silent', account, why: isSilence(code) ? code : null, message, detail: typeof detail === 'string' ? detail : null }
}

/** The names a refusal of a save gives its place. */
function placeBody(place: RefusedPlace): Readonly<Record<string, unknown>> {
  switch (place.kind) {
    case 'order':
      return { order: place.name, step: place.step }
    case 'job':
      return { job: place.name, step: place.step }
    case 'seat':
      return { seat: place.seat }
  }
}

/** One `step` event. `null` for what this build cannot read: its step stays without an answer, and that is said at the end. */
export function readStepEvent(data: string, steps: readonly CheckedStep[]): AnswerTo | null {
  let raw: unknown
  try {
    raw = JSON.parse(data)
  } catch {
    return null
  }
  if (!isRecord(raw) || typeof raw.step !== 'number') return null
  const asked = steps[raw.step]
  const answer = asked && readAnswer(raw, asked.place)
  return answer ? { at: raw.step, answer } : null
}

/**
 * Asks the steps and hands on each answer as it comes. Aborting `signal` is how a person stops waiting: the server
 * stops the question that is out, and does not ask the rest.
 */
export async function checkSteps(steps: readonly CheckedStep[], { onAnswer, ...options }: StreamOptions & {
  readonly onAnswer: (answer: AnswerTo) => void
}): Promise<CheckEnd> {
  const waiting = new Set(steps.keys())
  const end = await postStream('/api/v1/runtime/models/check', { steps: steps.map((step) => step.body) }, {
    ...options,
    onEvent: (name, data) => {
      const read = name === 'step' ? readStepEvent(data, steps) : null
      if (read !== null && waiting.delete(read.at)) onAnswer(read)
    },
    until: () => waiting.size === 0,
  })
  switch (end.kind) {
    case 'ended':
    case 'cut':
      return { kind: waiting.size === 0 ? 'over' : 'cut_off' }
    case 'stopped':
      return end
    case 'turned_down':
      return { kind: 'not_asked', message: end.message }
  }
}
