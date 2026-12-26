// Which elements were given a value, and whose words took it on from around them.
import { OF_WORDS } from './decides.ts'
import type { Place, Statement } from './places.ts'
import type { Readings } from './readings.ts'
import type { Wearer } from './won.ts'

export interface Worn { readonly screen: 'narrow' | 'wide' | 'night'; readonly by: Wearer; readonly property: string; readonly given: boolean }

const deciding = (said: readonly Statement[], w: Wearer, property: string): Statement | undefined => said[(w.won[property] ?? 0) - 1]
/** The values that an element was given for a property. A line has one for its width, and one for its colour. */
export const givenBy = (said: readonly Statement[], w: Wearer, property: string): readonly Place[] => deciding(said, w, property)?.places.filter(p => p.sets.includes(property)) ?? []

export function wearing(said: readonly Statement[], { narrow, wide, night }: Readings): ReadonlyMap<Place, readonly Worn[]> {
  const worn = new Map<Place, Worn[]>(), wear = (place: Place, by: Worn) => { const list = worn.get(place); if (list) list.push(by); else worn.set(place, [by]) }
  for (const [screen, wearers] of [['narrow', narrow.wearers], ['wide', wide.wearers], ['night', night?.wearers]] as const) for (const w of wearers?.values() ?? []) {
    for (const property of Object.keys(w.won)) for (const place of givenBy(said, w, property)) wear(place, { screen, by: w, property, given: true })
    if (!w.chars || !w.shown) continue
    for (const property of OF_WORDS) {
      let from: Wearer | undefined = w
      while (from && passesOn(deciding(said, from, property))) { const up: Wearer | undefined = wearers?.get(from.parent ?? ''); from = up && follows(from, up, property) ? up : undefined }
      if (from && from !== w) for (const place of givenBy(said, from, property)) wear(place, { screen, by: w, property, given: false })
    }
  }
  return worn
}

/** Whether an element has none of its own, or was told to take the one from around it. */
function passesOn(one: Statement | undefined): boolean {
  const [first, more] = one?.declaration.terms ?? []
  return !one || (!more && first?.kind === 'word' && /^(?:inherit|unset)$/i.test(first.text))
}

/** Whether an element takes this from the one around it. Lines are spaced by the size of their words. */
function follows(inner: Wearer, outer: Wearer, property: string): boolean {
  const one = inner.styles[property], other = outer.styles[property]
  if (property !== 'line-height' || one === other) return one === other
  const lead = (w: Wearer) => parseFloat(w.styles['line-height'] ?? '') / parseFloat(w.styles['font-size'] ?? '')
  return Math.abs(lead(inner) - lead(outer)) < 0.01
}
