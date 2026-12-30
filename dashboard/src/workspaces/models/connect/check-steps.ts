/**
 * Whether an answer comes: `POST /api/v1/runtime/models/check` puts one short question to one account of each step.
 *
 * The answers are `step` events of an SSE stream, one a step, in the order they come and not in that of the steps.
 * It uses up the allowance of the account, so it is asked when a person presses for it, or has just connected.
 */

import { parseUniqueJson } from '../../../lib/json-unique'
import { uuidV7 } from '../../../lib/uuid'
import { isRecord } from '../../../lib/type-guards'
import type { StepBody } from '../changes'
import { readRefusals, type Refusal, type RefusedPlace } from '../refusals'
import { say } from '../words'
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
  /** The account explicitly selected, or the first enabled call of the saved order. */
  readonly firstAccount: string | null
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

interface CheckIdentity {
  readonly check_id: string
  readonly expected_revision: string
}

const common = ['check_id', 'source_revision', 'step', 'account', 'answered', 'usable']
const only = (...fields: string[]) => {
  const allowed = new Set([...common, ...fields])
  return (raw: Readonly<Record<string, unknown>>) => Object.keys(raw).every((key) => allowed.has(key))
}

const answerKeys = only('model', 'seconds')
const silenceKeys = only('code', 'message', 'detail')
const refusalKeys = only('refusals')

function readAnswer(raw: Readonly<Record<string, unknown>>, step: CheckedStep): StepAnswer | null {
  const { account, answered, usable, model, seconds, code, message, detail, refusals } = raw
  if (account === null) {
    if (answered !== false || usable !== false || !refusalKeys(raw) || !Array.isArray(refusals) || !refusals.length) return null
    const placed = refusals.map((refusal: unknown) => (isRecord(refusal) ? { ...refusal, ...placeBody(step.place) } : refusal))
    return { kind: 'unasked', refusals: readRefusals({ refusals: placed }, '') }
  }
  if (typeof account !== 'string' || !account.trim() || account !== step.firstAccount) return null
  if (step.body.accounts && !step.body.accounts.includes(account)) return null
  if (answered === true) {
    if (!answerKeys(raw) || usable !== true || typeof seconds !== 'number' || !Number.isFinite(seconds) || seconds < 0) return null
    if (model !== null && (typeof model !== 'string' || !model.trim())) return null
    return { kind: 'answered', account, model, seconds }
  }
  if (!silenceKeys(raw) || answered !== false || typeof usable !== 'boolean' || typeof code !== 'string' || !code.trim()) return null
  if (typeof message !== 'string' || (detail !== null && typeof detail !== 'string')) return null
  return { kind: 'silent', account, why: isSilence(code) ? code : null, message, detail }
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
function readStepEvent(data: string, steps: readonly CheckedStep[], sent: CheckIdentity): AnswerTo | null {
  let raw: unknown
  try {
    raw = parseUniqueJson(data)
  } catch {
    return null
  }
  if (!isRecord(raw) || raw.check_id !== sent.check_id || raw.source_revision !== sent.expected_revision) return null
  if (typeof raw.step !== 'number' || !Number.isSafeInteger(raw.step) || raw.step < 0) return null
  const asked = steps[raw.step]
  const answer = asked && readAnswer(raw, asked)
  return answer ? { at: raw.step, answer } : null
}

/**
 * Asks the steps and hands on each answer as it comes. Aborting `signal` is how a person stops waiting: the server
 * stops the question that is out, and does not ask the rest.
 */
export async function checkSteps(steps: readonly CheckedStep[], { revision, onAnswer, ...options }: StreamOptions & {
  readonly revision: string
  readonly onAnswer: (answer: AnswerTo) => void
}): Promise<CheckEnd> {
  if (options.signal.aborted) return { kind: 'stopped' }
  let sent: CheckIdentity
  try {
    sent = { check_id: uuidV7(), expected_revision: revision }
  } catch {
    return { kind: 'not_asked', message: say('점검 ID를 만들 수 없어 호출하지 않았습니다.', 'Could not create a check ID. No question was sent.') }
  }
  const waiting = new Set(steps.keys())
  const end = await postStream('/api/v1/runtime/models/check', { ...sent, steps: steps.map((step) => step.body) }, {
    ...options,
    onEvent: (name, data) => {
      const read = name === 'step' ? readStepEvent(data, steps, sent) : null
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
