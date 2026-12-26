// What did not come along from where a foundation was read, in sentences.
import type { Span } from '../expression.ts'
import type { Loss, Outcome } from '../loss.ts'
import type { Stays } from './choices.ts'
import type { Decision } from './decisions.ts'
import type { Sort } from './decides.ts'
import type { Line } from './draft.ts'
import { wasMade } from './lines.ts'
import type { Statement } from './places.ts'
import { deep, type Term } from './syntax.ts'
import { textOf } from './value.ts'
import { grown, stepsOf, TABLET } from './widths.ts'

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

/** Tells of all in a list at once. Of an empty one there is nothing to tell. */
export const listing = (tell: Tell) => (all: readonly string[], outcome: Outcome, say: string): Loss[] => (all.length ? [tell(listed(all), outcome, say)] : [])

/** The values that are in no line, by their kind and by why. `rest` says where they are. */
export function leftOut(stay: readonly Stays[], tell: Tell, outcome: Outcome, rest: string, others = 'values'): Loss[] {
  const kindOf = ({ what, sort }: Stays) => (what.startsWith('--') ? 'custom properties' : sort ? SORTS[sort] : others)
  return [...Map.groupBy(stay, kindOf)].flatMap(([kind, some]) => [...Map.groupBy(some, s => s.why)].map(([why, all]) => tell(`${kind}: ${listed(all.map(s => s.what))}`, outcome, `${rest}, since ${why}.`)))
}

export const IN_REM = 'They were written in rem and are in px now, so they no longer grow with the size of text that a reader has set.'
export const ALONE = 'They were made of other values in a way that a foundation has no words for, or that comes to another value there. Each is a value by itself now.'
export const inRem = (terms: readonly Term[]): boolean => [...deep(terms)].some(t => t.kind === 'number' && t.unit === 'rem')

const px = (length: number): string => `${Number(length.toFixed(1))}px`
/** As much as somebody can see. */
const SEEN = 0.5
/** How lengths that now grow in a straight line went before, where that was another way. */
export function grew(decisions: readonly Decision[], screen: Span, tell: Tell): Loss[] {
  const each = decisions.flatMap(({ name, light, choices }) => (light.kind === 'number' && light.narrow !== light.wide ? choices.map(({ went }) => ({ name, light, went })) : []))
  const steps = new Map(each.flatMap(({ name, light, went }) => {
    const [first, then] = stepsOf(went) ?? []
    return first && then ? [[`${name} ${then.width}`, tell(name, 'approximated', `${px(first.px)} below ${then.width}px and ${px(then.px)} from there on became ${textOf(light)}, so it grows between ${screen.narrow}px and ${screen.wide}px instead of stepping.`)] as const] : []
  }))
  const off = new Set(each.flatMap(({ name, light, went }) => { const was = went.find(stop => stop.width === TABLET)?.px, is = grown(light, screen, TABLET); return was !== undefined && Math.abs(was - is) >= SEEN ? [`${name} is ${px(is)} and was ${px(was)}`] : [] }))
  return [...steps.values(), ...(off.size ? [tell(`a screen ${TABLET}px wide`, 'approximated', `There ${[...off].join(', ')}.`)] : [])]
}

/** What the lines say in other words than the style sheets did. */
export function reworded(decisions: readonly Decision[], lines: readonly Line[], plainly: ReadonlySet<Line>, said: readonly Statement[], tell: Tell): Loss[] {
  const names = (all: readonly { readonly name: string }[]) => listed(all.map(({ name }) => name)), lost: Loss[] = []
  const own = new Set(said.flatMap(({ declaration: { property, terms } }) => (inRem(terms) ? [property] : [])))
  const rem = decisions.filter(d => d.choices.some(c => (c.own === undefined ? c.places.some(p => inRem(p.terms)) : own.has(c.own))))
  if (rem.length) lost.push(tell(names(rem), 'approximated', IN_REM))

  const alone = lines.filter(l => (!l.made || plainly.has(l)) && decisions.some(d => d.name === l.name && wasMade(d)))
  if (alone.length) lost.push(tell(names(alone), 'frozen', ALONE))
  return lost
}

export const noted = (notes: readonly string[], tell: Tell): Loss[] =>
  (notes.length ? [tell(`comments: ${listed(notes)}`, 'dropped', 'They stood beside values that are lines of the foundation now. One that tells why can be written there after the word because.')] : [])
export const askedFor = (addresses: readonly string[], tell: Tell): Loss[] =>
  (addresses.length ? [tell(listed(addresses, 4), 'dropped', 'It asks for them from elsewhere, and nothing was fetched. What they style or show was not read.')] : [])
