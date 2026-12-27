/** The words of who has no row: the receivers beside the window, and the sleepers under the rows. */

import { at, el, keyed, put } from '../kit/elements'
import type { Faces } from '../kit/faces'
import type { Lighting } from '../kit/lighting'
import { fitName, type Measure } from '../kit/words'
import { directKeeper, isGone, receiverKey } from '../scene'
import type { Folded, Sleeper } from './beams'
import { facesOf, faceStep, LINE } from './beside'
import type { Sleeping } from './crowd'
import { FACE } from './fonts'
import type { Plan } from './plan'
import { tintOf } from './tints'

export interface StandLabels {
  readonly place: (plan: Plan, isKnown: (keeper: string) => boolean) => void
  readonly shine: (plan: Plan, shine: Lighting) => void
}

export function standLabels(layer: HTMLElement, faces: Faces, measure: Measure, completeNames: Set<string>): StandLabels {
  const sleepers = keyed<Sleeper>(layer, (s) => JSON.stringify([s.flow, s.receiver.end.key, Math.round(s.size), facesOf(s), s.tint]), (s) => {
    const shown = facesOf(s), made = el('div', 'sleeper', ...shown.map((name) => faces.make(name, s.size)))
    if (shown.length === 0) made.append(el('span', 'gem'))
    made.style.setProperty('--h', String(tintOf(s.tint).light[2]))
    made.style.setProperty('--lap', `${faceStep(s) - s.size}px`)
    made.append(el('span', 'name', el('span', ''), ''), el('i', ''), el('small', ''))
    return made
  }, (s, element) => {
    at(element, s.x, s.y - s.size / 2)
    const name = element.querySelector<HTMLElement>('.name')
    if (name !== null) {
      const keeper = directKeeper(s.receiver.end)
      if (keeper !== undefined && !s.name.clipped) completeNames.add(keeper)
      name.style.fontSize = `${s.name.size}px`
      put(name.firstElementChild, s.name.head)
      if (name.lastChild !== null) name.lastChild.textContent = s.name.tail
    }
    put(element.querySelector('i'), s.count)
    put(element.querySelector('small'), s.state)
    element.classList.toggle('lost', s.receiver.lost !== null || isGone(s.receiver.end))
  })
  const folded = keyed<Folded>(layer, (f) => f.flow, () => el('div', 'over'), (f, element) => {
    at(element, f.x, f.y - LINE / 2)
    put(element, `외 ${f.count}`)
  })
  const crowd = keyed<Sleeping & { readonly size: number; readonly room: number | null; readonly known: boolean }>(layer, (s) => JSON.stringify([s.keeper, Math.round(s.size), s.room !== null]), (s) => {
    const made = el('div', 'asleep', faces.make(s.keeper, s.size))
    if (s.room !== null) made.append(el('span', 'name', el('span', ''), ''))
    return made
  }, (s, element) => {
    at(element, s.x - s.size / 2, s.y - s.size / 2)
    element.classList.toggle('unknown', !s.known)
    const name = element.querySelector<HTMLElement>('.name')
    if (s.room === null || name === null) return
    const fitted = fitName(s.keeper, s.room, { from: 15, to: 12 }, (size) => `600 ${size}px ${FACE.name}`, measure)
    if (!fitted.clipped) completeNames.add(s.keeper)
    name.style.fontSize = `${fitted.size}px`
    put(name.firstElementChild, fitted.head)
    if (name.lastChild !== null) name.lastChild.textContent = fitted.tail
  })

  return {
    place(plan, isKnown) {
      sleepers.sync(plan.light.sleepers)
      folded.sync(plan.light.folded)
      const { crowd: now } = plan
      crowd.sync((now?.faces ?? []).map((s) => ({ ...s, size: now?.size ?? 0, room: now?.named === true ? now.pitch.x - 8 : null, known: isKnown(s.keeper) })))
    },
    shine(plan, shine) {
      const lit = new Map(plan.light.beams.map((b) => [b.key, shine.line(b.flow, b.keepers)]))
      sleepers.each((s, element) => { element.classList.toggle('off', !(lit.get(receiverKey(s.flow, s.receiver.end.key)) ?? true)) })
      folded.each((f, element) => { element.classList.toggle('off', !shine.flow(f.flow)) })
      crowd.each((s, element) => {
        element.classList.toggle('off', !shine.keeper(s.keeper))
        element.classList.toggle('near', shine.near === s.keeper)
      })
    },
  }
}
