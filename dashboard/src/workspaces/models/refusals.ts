/** Why the server did not save a change: the closed list of its reasons, read off the answer. */

import { isRecord, isStringArray } from '../../lib/type-guards'
import type { SeatName } from './model-types'

/** Where a refusal belongs. `step` counts from 0 and is `null` when it is about the whole list. */
export type RefusedPlace =
  | { readonly kind: 'order'; readonly name: string; readonly step: number | null }
  | { readonly kind: 'job'; readonly name: string; readonly step: number | null }
  | { readonly kind: 'seat'; readonly seat: SeatName }

export type Refusal =
  | { readonly code: 'unknown_service'; readonly place: RefusedPlace; readonly service: string }
  | { readonly code: 'unknown_window'; readonly place: RefusedPlace; readonly service: string; readonly model: string }
  | { readonly code: 'effort_not_taken'; readonly place: RefusedPlace; readonly takes: readonly string[] }
  | { readonly code: 'window_too_small'; readonly place: RefusedPlace; readonly window: number; readonly floor: number }
  | { readonly code: 'request_refused'; readonly place: RefusedPlace; readonly detail: string }
  | { readonly code: 'nobody_answers'; readonly place: RefusedPlace }
  | { readonly code: 'accounts_undecided'; readonly service: string; readonly accounts: readonly string[] }
  | {
      readonly code: 'order_in_use'
      readonly order: string
      readonly keepers: readonly string[]
      readonly decisions: readonly string[]
      readonly isDefault: boolean
      readonly isSpare: boolean
    }
  | { readonly code: 'order_exists'; readonly order: string }
  /** The settings already have `known`, and a name that differs from it only in upper and lower case is taken for it. */
  | {
      readonly code: 'differs_only_in_case'
      readonly what: 'order' | 'model' | 'account'
      readonly name: string
      readonly known: string
    }
  | { readonly code: 'order_absent'; readonly order: string }
  | {
      readonly code: 'model_in_use'
      readonly service: string
      readonly model: string
      readonly orders: readonly string[]
      readonly jobs: readonly string[]
      readonly seats: readonly SeatName[]
    }
  /** An internal job calls an account that does not say how many calls it takes at once, or how long to wait for it. */
  | { readonly code: 'count_missing' | 'deadline_missing'; readonly place: RefusedPlace; readonly account: string }
  /** The model does not do the work of the place it was put in. Elsewhere it may be fine. */
  | {
      readonly code: 'answer_form_unstated' | 'service_does_no_jobs' | 'cannot_judge' | 'reads_no_images' | 'makes_no_images'
      readonly place: RefusedPlace
    }
  /** An internal job that runs only with a limit on its answers has none. */
  | { readonly code: 'limit_missing'; readonly job: string }
  | { readonly code: 'invalid'; readonly path: string; readonly message: string }
  /** A reason this build cannot read. The server's own sentence is all there is to show. */
  | { readonly code: 'unreadable'; readonly message: string }

const isSeat = (raw: unknown): raw is SeatName => raw === 'reads_images' || raw === 'makes_images'

function readPlace(raw: Readonly<Record<string, unknown>>): RefusedPlace | null {
  const step = typeof raw.step === 'number' ? raw.step : null
  if (typeof raw.order === 'string') return { kind: 'order', name: raw.order, step }
  if (typeof raw.job === 'string') return { kind: 'job', name: raw.job, step }
  if (isSeat(raw.seat)) return { kind: 'seat', seat: raw.seat }
  return null
}

function readRefusal(raw: Readonly<Record<string, unknown>>): Refusal | null {
  const { code, service, model, order } = raw
  const place = readPlace(raw)
  switch (code) {
    case 'unknown_service':
      return place && typeof service === 'string' ? { code, place, service } : null
    case 'unknown_window':
      return place && typeof service === 'string' && typeof model === 'string' ? { code, place, service, model } : null
    case 'effort_not_taken':
      return place && isStringArray(raw.takes) ? { code, place, takes: raw.takes } : null
    case 'window_too_small':
      return place && typeof raw.window === 'number' && typeof raw.floor === 'number'
        ? { code, place, window: raw.window, floor: raw.floor }
        : null
    case 'request_refused':
      return place && typeof raw.detail === 'string' ? { code, place, detail: raw.detail } : null
    case 'nobody_answers':
    case 'answer_form_unstated':
    case 'service_does_no_jobs':
    case 'cannot_judge':
    case 'reads_no_images':
    case 'makes_no_images':
      return place && { code, place }
    case 'count_missing':
    case 'deadline_missing':
      return place && typeof raw.account === 'string' ? { code, place, account: raw.account } : null
    case 'limit_missing':
      return typeof raw.job === 'string' ? { code, job: raw.job } : null
    case 'accounts_undecided':
      return typeof service === 'string' && isStringArray(raw.accounts) ? { code, service, accounts: raw.accounts } : null
    case 'order_in_use':
      return typeof order === 'string' && isStringArray(raw.keepers) && isStringArray(raw.decisions) && typeof raw.default === 'boolean' && typeof raw.spare === 'boolean'
        ? { code, order, keepers: raw.keepers, decisions: raw.decisions, isDefault: raw.default, isSpare: raw.spare }
        : null
    case 'order_exists':
    case 'order_absent':
      return typeof order === 'string' ? { code, order } : null
    case 'differs_only_in_case': {
      const { kind: what, name, known } = raw
      return (what === 'order' || what === 'model' || what === 'account') && typeof name === 'string' && typeof known === 'string'
        ? { code, what, name, known }
        : null
    }
    case 'model_in_use':
      return typeof service === 'string' && typeof model === 'string' && isStringArray(raw.orders) && isStringArray(raw.jobs)
        && Array.isArray(raw.seats) && raw.seats.every(isSeat)
        ? { code, service, model, orders: raw.orders, jobs: raw.jobs, seats: raw.seats }
        : null
    case 'invalid':
      return typeof raw.path === 'string' && typeof raw.message === 'string' ? { code, path: raw.path, message: raw.message } : null
    default:
      return null
  }
}

/**
 * The refusals of a 400 answer. One that cannot be read stands as the server's
 * sentence, so none is dropped. An answer that lists none is a failure to
 * save, such as a lock or a file that cannot be read, and not a refusal.
 */
export function readRefusals(body: unknown, sentence: string): readonly Refusal[] {
  const listed: readonly unknown[] = isRecord(body) && Array.isArray(body.refusals) ? body.refusals : []
  return listed.map((raw) => (isRecord(raw) ? readRefusal(raw) : null) ?? { code: 'unreadable', message: sentence })
}

/** The place a refusal is shown at, or `null` when it is about no step list. */
export function placeOf(refusal: Refusal): RefusedPlace | null {
  switch (refusal.code) {
    case 'unknown_service':
    case 'unknown_window':
    case 'effort_not_taken':
    case 'window_too_small':
    case 'request_refused':
    case 'nobody_answers':
    case 'count_missing':
    case 'deadline_missing':
    case 'answer_form_unstated':
    case 'service_does_no_jobs':
    case 'cannot_judge':
    case 'reads_no_images':
    case 'makes_no_images':
      return refusal.place
    case 'accounts_undecided':
    case 'order_in_use':
    case 'order_exists':
    case 'differs_only_in_case':
    case 'order_absent':
    case 'model_in_use':
    case 'limit_missing':
    case 'invalid':
    case 'unreadable':
      return null
  }
}

/** Whether no other setting of the step helps, so that the list can only be saved without it, or with another model there. */
export function isOfTheModel({ code }: Refusal): boolean {
  switch (code) {
    case 'unknown_service':
    case 'nobody_answers':
    case 'answer_form_unstated':
    case 'service_does_no_jobs':
    case 'cannot_judge':
    case 'reads_no_images':
    case 'makes_no_images':
      return true
    case 'unknown_window':
    case 'effort_not_taken':
    case 'window_too_small':
    case 'request_refused':
    case 'accounts_undecided':
    case 'order_in_use':
    case 'order_exists':
    case 'differs_only_in_case':
    case 'order_absent':
    case 'model_in_use':
    case 'count_missing':
    case 'deadline_missing':
    case 'limit_missing':
    case 'invalid':
    case 'unreadable':
      return false
  }
}
