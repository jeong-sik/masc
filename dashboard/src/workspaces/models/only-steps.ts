/**
 * The steps that nobody would answer without one account, and that go with it when it is disconnected. What the screen
 * counts here is there to be read before the press. The server alone decides, and names the ones that go.
 */

import { stepBody } from './changes'
import { accountsFor, ownSteps, type ModelSettings, type ModelStep } from './model-types'
import { everyPlace, type ModelPlace, type PlaceIn } from './parts'
import type { RefusedPlace } from './refusals'

/**
 * Whether only this account answers a step. It is read off the accounts of the service: the calls of an image seat name
 * just the one it calls now.
 */
export function answersAlone(settings: ModelSettings, account: string): (step: ModelStep) => boolean {
  return ({ service, ownAccounts }) => {
    const called = accountsFor(settings, service, ownAccounts)
    const mine = called.find(({ name }) => name === account)
    if (!mine) return false
    return ownAccounts?.length === 1 || (mine.enabled && called.every((one) => one === mine || !one.enabled))
  }
}

export function placesOnlyOf(settings: ModelSettings, account: string): readonly ModelPlace[] {
  const isAlone = answersAlone(settings, account)
  return everyPlace(settings).filter(({ step }) => isAlone(step))
}

/** The steps that go with an account, as the person has seen them. */
export interface Lost {
  /** The revision of the settings they were read off. */
  readonly on: string
  readonly places: readonly ModelPlace[]
}

const isAt = (at: PlaceIn, place: RefusedPlace): boolean => (at.kind === 'seat'
  ? place.kind === 'seat' && place.seat === at.seat
  : place.kind === at.kind && place.name === at.name && place.step === at.step)

/**
 * The steps a refusal says would go, which are all of them. `null` when it was turned down for anything that agreeing to
 * lose steps does not settle, such as a job whose other steps cannot be called either.
 */
export function namedBy(refusals: readonly { readonly code: string; readonly place?: RefusedPlace }[], settings: ModelSettings): readonly ModelPlace[] | null {
  const all = everyPlace(settings)
  const places: ModelPlace[] = []
  for (const { code, place } of refusals) {
    if (code !== 'nobody_answers' || !place) return null
    // An order that would be empty is named besides its steps.
    if (place.kind === 'order' && place.step === null) continue
    const named = all.find(({ in: at }) => isAt(at, place))
    if (!named) return null
    places.push(named)
  }
  return places.length > 0 ? places : null
}

/** Whether the same step still stands at the same place. */
export const isSamePlace = (a: ModelPlace, b: ModelPlace): boolean =>
  JSON.stringify([a.in, stepBody(a.step)]) === JSON.stringify([b.in, stepBody(b.step)])

/** The names of the orders, or of the jobs, that would lose every step they have. */
export function emptied(settings: ModelSettings, kind: 'order' | 'job', places: readonly ModelPlace[]): readonly string[] {
  const lists: readonly { readonly name: string; readonly steps: readonly ModelStep[] }[] = kind === 'order' ? settings.orders : settings.jobs.map((job) => ({ name: job.name, steps: ownSteps(job) }))
  return lists.flatMap(({ name, steps }) => {
    const lost = places.filter(({ in: at }) => at.kind === kind && at.name === name)
    return lost.length > 0 && lost.length === steps.length ? [name] : []
  })
}
