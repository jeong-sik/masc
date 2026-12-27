// What did not come along from where a foundation was read, in sentences.
import { cssName } from '../css.ts'
import { GENERIC, type Span, type Value } from '../expression.ts'
import type { Outcome } from '../loss.ts'
import { deep, termsOf } from '../syntax.ts'
import type { Comes } from './ask.ts'
import type { Choice, Stays } from './choices.ts'
import type { Decision } from './decisions.ts'
import type { Sort } from './decides.ts'
import type { Line } from './draft.ts'
import { wasMade } from './lines.ts'
import { pictured, type Readings } from './readings.ts'
import { isVivid, textOf } from './value.ts'
import { grown, stepsOf, type Stop, TABLET } from './widths.ts'

/** One sentence, and all that it is said of. */
export interface Told {
  readonly what: readonly string[]
  /** What they are, where that does not show. */
  readonly kind: string | undefined
  readonly outcome: Outcome
  readonly say: string
}
export const tell = (what: string, outcome: Outcome, say: string): Told => ({ what: [what], kind: undefined, outcome, say })
/** The same of each of them. Of an empty list there is nothing to tell. */
export const tellAll = (what: readonly string[], outcome: Outcome, say: string, kind?: string): Told[] => (what.length ? [{ what: [...new Set(what)], kind, outcome, say }] : [])

const SORTS: Readonly<Record<Sort, string>> = {
  colour: 'colours', face: 'font families', size: 'sizes', ratio: 'ratios', weight: 'weights', lead: 'line heights', track: 'letter spacings', space: 'spaces', measure: 'widths',
  radius: 'corners', line: 'widths of lines', shadow: 'shadows', angle: 'angles', time: 'durations', curve: 'curves',
}
const MANY = 12
export const listed = (all: readonly string[], most = MANY): string => (all.length > most ? `${all.slice(0, most).join(', ')} and ${all.length - most} more` : all.join(', '))

const BEGINNINGS = 10
/** How these names begin, the most first. The largest part is taken apart further for as long as the list stays short. */
export function beginnings(names: readonly string[]): string[] {
  if (!names.length) return []
  const startOf = (name: string, words: number) => name.split(/(?<=[.-])/).slice(0, words).join('')
  let parts: readonly { readonly words: number; readonly names: readonly string[] }[] = [{ words: 0, names }]
  for (;;) {
    const largest = parts.reduce((most, part) => (part.names.length > most.names.length ? part : most)), words = largest.words + 1
    if (largest.names.length < 2) break
    const apart = [...Map.groupBy(largest.names, name => startOf(name, words)).values()].map(alike => ({ words, names: alike })), [first = ''] = largest.names
    // Dashes alone say nothing of a name, so what begins with those is taken apart in any case.
    if (/[^.-]/.test(startOf(first, largest.words)) && apart.length > 1 && parts.length - 1 + apart.length > BEGINNINGS) break
    parts = parts.flatMap(part => (part === largest ? apart : [part]))
  }
  const shown = parts.toSorted((a, b) => b.names.length - a.names.length).slice(0, BEGINNINGS), others = names.length - shown.reduce((sum, part) => sum + part.names.length, 0)
  return [...shown.map(({ words, names: [first = '', ...more] }) => (more.length ? `${startOf(first, words)}* ${more.length + 1}` : first)), ...(others ? [`and ${others} others`] : [])]
}

/** The values that are in no line, by their kind and by why. `rest` says where they are. */
export function leftOut(stay: readonly Stays[], outcome: Outcome, rest: string, others = 'values'): Told[] {
  const kindOf = ({ what, sort }: Stays) => (what.startsWith('--') ? 'custom properties' : sort ? SORTS[sort] : others)
  return [...Map.groupBy(stay, kindOf)].flatMap(([kind, some]) => [...Map.groupBy(some, s => s.why)].flatMap(([why, all]) => tellAll(all.map(s => s.what), outcome, `${rest}, since ${why}.`, kind)))
}

export const ALONE = 'They were made of other values in a way that a foundation has no words for, or that comes to another value there. Each is a value by itself now.'
/** Where a value is another one by the way that it is written here, and how. */
const ANEW: readonly (readonly [is: (text: string, comes: Comes) => boolean, say: string])[] = [
  [text => [...deep(termsOf(text))].some(t => t.kind === 'number' && t.unit === 'rem'), 'They were written in rem and are in px now, so they no longer grow with the size of text that a reader has set.'],
  [isVivid, 'They are more vivid than sRGB has room for, and are here what a screen of sRGB shows of them.'],
  [text => termsOf(text).some(t => t.kind === 'string' && GENERIC.has(t.text.slice(1, -1).toLowerCase())), 'A word such as sans-serif stood in quotes, which makes it the name of a font. Here it means any font of that kind.'],
]
/** A line whose value stands there itself, and the texts that it was read from. */
export interface Itself { readonly name: string; readonly from: readonly (readonly [text: string, comes: Comes])[] }
export const anew = (lines: readonly Itself[]): Told[] =>
  ANEW.flatMap(([is, say]) => tellAll(lines.filter(({ from }) => from.some(([text, comes]) => is(text, comes))).map(({ name }) => name), 'approximated', say))

const px = (length: number): string => `${Number(length.toFixed(1))}px`
/** As much as somebody can see. */
const SEEN = 0.5
/** A line, and what its length was on every screen, wherever that was read. */
interface Went { readonly name: string; readonly light: Value; readonly choices: readonly { readonly went: readonly Stop[] }[] }
/** How lengths that now grow in a straight line went before, where that was another way. */
export function grew(lines: readonly Went[], screen: Span): Told[] {
  const each = lines.flatMap(({ name, light, choices }) => (light.kind === 'number' && light.narrow !== light.wide ? choices.map(({ went }) => ({ name, light, went })) : []))
  const steps = new Map(each.flatMap(({ name, light, went }) => {
    const [first, then] = stepsOf(went) ?? []
    return first && then ? [[`${name} ${then.width}`, tell(name, 'approximated', `${px(first.px)} below ${then.width}px and ${px(then.px)} from there on became ${textOf(light)}, so it grows between ${screen.narrow}px and ${screen.wide}px instead of stepping.`)] as const] : []
  }))
  const off = each.flatMap(({ name, light, went }) => { const was = went.find(stop => stop.width === TABLET)?.px, is = grown(light, screen, TABLET); return was !== undefined && Math.abs(was - is) >= SEEN ? [`${name} is ${px(is)} and was ${px(was)}`] : [] })
  return [...steps.values(), ...tellAll(off, 'approximated', `Here a length grows in a straight line from ${screen.narrow}px to ${screen.wide}px.`, `on a screen ${TABLET}px wide`)]
}

/** The custom properties that have another name in the foundation, each with that name. */
export const calledAnew = (decisions: readonly Decision[]): string[] => decisions.flatMap(({ name, choices: [{ own }] }) => (own === undefined || own === cssName(name) ? [] : [`${own} is ${name}`]))

/** What the lines say in other words than the style sheets did. */
export function reworded(decisions: readonly Decision[], lines: readonly Line[], plainly: ReadonlySet<Line>, readings: Readings): Told[] {
  const itself = new Set(lines.filter(l => !l.made || plainly.has(l)).map(l => l.name)), alone = decisions.filter(d => itself.has(d.name))
  const from = ({ own, places }: Choice) => pictured(readings).flatMap(({ rooted, comes }) => (own === undefined ? places.map(p => p.text) : rooted[own] === undefined ? [] : [rooted[own]]).map(text => [text, comes] as const))
  return [...anew(alone.map(({ name, choices }) => ({ name, from: choices.flatMap(from) }))), ...tellAll(alone.filter(wasMade).map(d => d.name), 'frozen', ALONE)]
}

export const noted = (notes: readonly string[]): Told[] =>
  tellAll(notes, 'dropped', 'They stood beside values that are lines of the foundation now. One that tells why can be written there after the word because.', 'comments')
export const askedFor = (addresses: readonly string[]): Told[] => tellAll(addresses, 'dropped', 'It asks for them from elsewhere, and nothing was fetched. What they style or show was not read.')
