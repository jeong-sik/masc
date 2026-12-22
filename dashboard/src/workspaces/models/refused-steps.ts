/**
 * Which step on the screen says why it was refused. The server numbers the steps as they were sent, and the list can
 * have changed since: a refusal goes with the step and not with the number.
 */

import { chainOf, stepAt, stepKeys, type StepAt } from './chain-edits'
import type { Entry } from './entries'
import { seatName, stepsOf, type ModelSettings, type ModelStep } from './model-types'
import type { Target } from './parts'
import { isOfTheModel, placeOf, type Refusal, type RefusedPlace } from './refusals'

/** The key of the one step a media seat has. */
export const SEAT_STEP = 'seat'

/** Whether a refusal is about the list, or the seat, that the edit is of. */
export function isOfTarget(place: RefusedPlace, target: Target): boolean {
  if (place.kind === 'seat') return target.kind === 'seat' && target.seat === place.seat
  const chain = chainOf(target)
  return chain !== null && chain.kind === place.kind && chain.name === place.name
}

export const refusalsOf = ({ state }: Entry): readonly Refusal[] => (state.kind === 'refused' ? state.refusals : [])

/** The key of the step that says a refusal, or `null` when none does and it is for the note to say. */
export function saidAt(refusal: Refusal, { edit: { target }, state }: Entry, shown: ModelSettings): string | null {
  const place = placeOf(refusal)
  if (state.kind !== 'refused' || place === null || !isOfTarget(place, target)) return null
  if (place.kind === 'seat') {
    return shown.media.some((entry) => seatName(entry.seat) === place.seat && entry.step) ? SEAT_STEP : null
  }
  const keysIn = (settings: ModelSettings) => stepKeys(stepsOf(settings, place) ?? [])
  const key = place.step === null ? undefined : keysIn(state.sent)[place.step]
  return key !== undefined && keysIn(shown).includes(key) ? key : null
}

/** The refusals that the step of one key says. */
export function refusalsAt(notes: readonly Entry[], shown: ModelSettings, key: string): readonly Refusal[] {
  return notes.flatMap((entry) => refusalsOf(entry).filter((refusal) => saidAt(refusal, entry, shown) === key))
}

/** The steps no setting helps, when they are all that is wrong and others are left. */
export function wrongModels({ edit: { target }, state }: Entry, shown: ModelSettings): readonly { readonly at: StepAt; readonly step: ModelStep }[] {
  const chain = chainOf(target)
  if (state.kind !== 'refused' || chain === null) return []
  const steps = stepsOf(state.sent, chain) ?? []
  const wrong = new Set(state.refusals.map((refusal) => {
    const place = placeOf(refusal)
    return isOfTheModel(refusal) && place !== null && place.kind !== 'seat' && isOfTarget(place, target) ? place.step : null
  }))
  const out = [...wrong].flatMap((index) => {
    const at = index === null ? null : stepAt(steps, index)
    const step = index === null ? undefined : steps[index]
    return at && step ? [{ at, step }] : []
  })
  return out.length === wrong.size && out.length < (stepsOf(shown, chain)?.length ?? 0) ? out : []
}
