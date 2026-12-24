/** Why the server refused something, with the places each reason holds for. */

import { resolveCopy } from '../../lib/copy'
import { chainTarget } from './chain-edits'
import { stepsOf, type ModelSettings } from './model-types'
import { spotOf, type Target } from './parts'
import { refusalWords } from './refusal-words'
import { placeOf, type RefusedPlace } from './refusals'
import type { NotSaved } from './save-line'
import { chainWords, listWords, say, seatWords } from './words'

/** Where a refusal belongs, as seen from what was changed. The server numbers the steps as they were sent. */
function placeWords(place: RefusedPlace, target: Target | null, sent: ModelSettings | null): string {
  const isHere = target !== null && spotOf(place.kind === 'seat' ? place : chainTarget(place)) === spotOf(target)
  if (place.kind === 'seat') return isHere ? '' : resolveCopy(seatWords(place.seat).name)
  const number = place.step === null ? null : place.step + 1
  const step = sent && place.step !== null ? stepsOf(sent, place)?.[place.step] : undefined
  return [
    ...(isHere ? [] : [resolveCopy(chainWords(place))]),
    ...(number === null ? [] : [step ? say(`${number}번 ${step.model}`, `number ${number}, ${step.model}`) : say(`${number}번`, `number ${number}`)]),
  ].join(' ')
}

/**
 * Each reason once, with the places it holds for: one limit can be too low for every step there is. `target` is what was
 * changed, which needs no name where the person is looking at it.
 */
export function reasonsOf(why: NotSaved, stored: ModelSettings, target: Target | null = null): readonly string[] {
  if (why.kind !== 'refused') return []
  const places = new Map<string, readonly string[]>()
  for (const refusal of why.refusals) {
    const place = placeOf(refusal)
    const where = place ? placeWords(place, target, why.sent) : ''
    const reason = resolveCopy(refusalWords(refusal, stored))
    places.set(reason, [...places.get(reason) ?? [], ...(where ? [where] : [])])
  }
  return [...places].map(([reason, where]) => (where.length > 0 ? `${listWords(where)}: ${reason}` : reason))
}
