// What did not come along from where a foundation was read, in sentences.
import type { Loss, Outcome } from '../loss.ts'
import { USUAL_SCREEN } from '../values.ts'
import type { Stays } from './choices.ts'
import type { Decision } from './decisions.ts'
import type { Sort } from './decides.ts'
import type { Line } from './draft.ts'
import { wasMade } from './lines.ts'
import type { Statement } from './places.ts'
import { deep, type Term } from './syntax.ts'

export type Tell = (what: string, outcome: Outcome, say: string) => Loss
export const teller = (from: string): Tell => (what, outcome, say) => ({ in: from, what, outcome, say })

const SORTS: Readonly<Record<Sort, string>> = {
  colour: 'colours', face: 'font families', size: 'sizes', ratio: 'ratios', weight: 'weights', lead: 'line heights', track: 'letter spacings', space: 'spaces', measure: 'widths',
  radius: 'corners', line: 'widths of lines', shadow: 'shadows', time: 'durations', curve: 'curves',
}
const MANY = 12
export function listed(all: readonly string[], most = MANY): string {
  const each = [...new Set(all)]
  return each.length > most ? `${each.slice(0, most).join(', ')} and ${each.length - most} more` : each.join(', ')
}

/** The values that are in no line, by their kind and by why. `rest` says where they are. */
export function leftOut(stay: readonly Stays[], tell: Tell, outcome: Outcome, rest: string): Loss[] {
  const kindOf = ({ what, sort }: Stays) => (what.startsWith('--') ? 'custom properties' : sort ? SORTS[sort] : 'values')
  return [...Map.groupBy(stay, kindOf)].flatMap(([kind, some]) => [...Map.groupBy(some, s => s.why)].map(([why, all]) => tell(`${kind}: ${listed(all.map(s => s.what))}`, outcome, `${rest}, since ${why}.`)))
}

/** What the lines say in other words than the style sheets did. */
export function reworded(decisions: readonly Decision[], lines: readonly Line[], plainly: ReadonlySet<Line>, said: readonly Statement[], tell: Tell): Loss[] {
  const names = (all: readonly { readonly name: string }[]) => listed(all.map(({ name }) => name)), lost: Loss[] = []
  const ranges = lines.filter(({ light }) => light.kind === 'number' && light.narrow !== light.wide)
  if (ranges.length) lost.push(tell(names(ranges), 'approximated', `On screens ${USUAL_SCREEN.narrow}px and ${USUAL_SCREEN.wide}px wide they are what they were. In between they grow in a straight line, and there the style sheet can have had steps.`))

  const inRem = (terms: readonly Term[]) => [...deep(terms)].some(t => t.kind === 'number' && t.unit === 'rem')
  const own = new Set(said.flatMap(({ declaration: { property, terms } }) => (inRem(terms) ? [property] : [])))
  const rem = decisions.filter(d => d.choices.some(c => (c.own === undefined ? c.places.some(p => inRem(p.terms)) : own.has(c.own))))
  if (rem.length) lost.push(tell(names(rem), 'approximated', 'They were written in rem and are in px now, so they no longer grow with the size of text that a reader has set.'))

  const alone = lines.filter(l => (!l.made || plainly.has(l)) && decisions.some(d => d.name === l.name && wasMade(d)))
  if (alone.length) lost.push(tell(names(alone), 'frozen', 'They were made of other values in a way that a foundation has no words for, or that comes to another value there. Each is a value by itself now.'))
  return lost
}

export const noted = (notes: readonly string[], tell: Tell): Loss[] =>
  (notes.length ? [tell(`comments: ${listed(notes)}`, 'dropped', 'They stood beside values that are lines of the foundation now. One that tells why can be written there after the word because.')] : [])
export const askedFor = (addresses: readonly string[], tell: Tell): Loss[] =>
  (addresses.length ? [tell(listed(addresses, 4), 'dropped', 'It asks for them from elsewhere, and nothing was fetched. What they style or show was not read.')] : [])
