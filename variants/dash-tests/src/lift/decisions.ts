// The decisions of a page: its choices put together where they are one, and
// each given a name. A choice that was made once, for one thing, is none; it
// stays in the sheet and is told.
import { type Colour, fromHex } from '../colour.ts'
import { cssName } from '../css.ts'
import type { Span, Value } from '../expression.ts'
import { NAME, SCREEN } from '../foundation.ts'
import type { Choice, Stays } from './choices.ts'
import type { Course } from './course.ts'
import type { Sort } from './decides.ts'
import { spaced } from './kept.ts'
import { isOurs } from './places.ts'
import { shownAs } from './roles.ts'
import { type Role, sharedAs } from './shared.ts'
import { textOf } from './value.ts'

export interface Decision extends Course {
  readonly name: string
  readonly sort: Sort
  /** The first one is a custom property where the page has one for it. */
  readonly choices: readonly [Choice, ...Choice[]]
  /** Nothing tells what it is for, so it is called by its look or its place in a row. */
  readonly isPlain: boolean
}

/** The same value is the same decision here. A space of 24px can be there for many reasons. */
const BY_VALUE: ReadonlySet<Sort> = new Set(['colour', 'face', 'size', 'shadow', 'time', 'curve'])
/** How many places write a value before it is a decision, where nothing tells its role. */
const PLACES: Readonly<Record<Sort, number>> = { colour: 1, face: 1, size: 1, ratio: 1, weight: 1, lead: 2, track: 2, space: 3, measure: 2, radius: 2, line: 3, shadow: 2, angle: 1, time: 1, curve: 1 }
/** A drawing is full of colours that are its own. */
const IN_DRAWINGS = 2
const ONCE = 'they are written so seldom that nothing tells what they are for'
const ELSEWHERE = 'they show only in a state, or at a width that was not drawn'

// -- Plain names, for what has no role and no name of its author. --

const HUES: readonly (readonly [to: number, name: string])[] = [[15, 'pink'], [42, 'red'], [75, 'orange'], [112, 'yellow'], [165, 'green'], [205, 'teal'], [280, 'blue'], [328, 'purple']]
/** What a person would call a colour, by its lightness, chroma and hue. */
export function hueName({ l, c, h }: Colour): string {
  const name = HUES.find(([to]) => h < to)?.[1] ?? 'pink', isWarm = name === 'orange' || name === 'yellow', isPale = l > 0.88
  // Beside white the eye sees a little colour, and elsewhere it takes it for grey.
  if (c < (isPale ? 0.01 : 0.03) && !(isWarm && l > 0.6 && c > 0.02)) return l > 0.97 ? 'white' : l < 0.22 ? 'black' : 'grey'
  if (isPale && c < 0.06) return isWarm ? 'cream' : `pale-${name}`
  if (isWarm && l < 0.55) return 'brown'
  if (isWarm && c < 0.09) return 'sand'
  return name === 'blue' && l < 0.42 ? 'navy' : name
}
/** What fonts of these weights are called. */
const WEIGHTS: Readonly<Record<string, string>> = { 100: 'thin', 200: 'extralight', 300: 'light', 400: 'regular', 500: 'medium', 600: 'semibold', 700: 'bold', 800: 'extrabold', 900: 'heavy' }
export const PLAIN: Readonly<Record<Sort, string>> = { colour: 'colour', face: 'face', size: 'size', ratio: 'ratio', weight: 'weight', lead: 'leading', track: 'track', space: 'space', measure: 'width', radius: 'radius', line: 'line', shadow: 'shadow', angle: 'angle', time: 'time', curve: 'ease' }
/** Those that are counted: words from the largest, all else from the smallest. */
const RANKED: ReadonlySet<Sort> = new Set(['size', 'space', 'lead', 'track', 'measure', 'line', 'time'])

/** What a value is called by its look alone. A colour can be shown on another one. */
export function plainName(sort: Sort, light: Value, shown = light.kind === 'colour' ? light.colour : undefined): string {
  if (sort === 'colour' && shown) return hueName(shown)
  if (sort === 'weight') return WEIGHTS[textOf(light)] ?? PLAIN.weight
  return light.kind === 'face' && light.families.at(-1)?.toLowerCase() === 'monospace' ? 'mono.face' : PLAIN[sort]
}
const looksOf = ({ sort, light, choices: [first] }: Omit<Decision, 'name' | 'isPlain'>): string => plainName(sort, light, sort === 'colour' ? fromHex(shownAs(first) ?? '') : undefined)

/** Two words that begin a line of another kind. */
export const RESERVED: readonly string[] = [SCREEN, 'keep']
/** Any text in the letters of a name, part by part between its full stops, and an é as an e. Empty where it has none of them. */
export const worded = (text: string): string => spaced(text).normalize('NFKD').replace(/\p{M}/gu, '').split('.').map(part => part.replace(/[^a-z\d-]+/g, '-').replace(/^-+|-+$/g, '')).filter(Boolean).join('.')
/** A custom property as a name of a foundation, in the shared spelling where it is the same word. */
export function spelled(property: string): string | undefined {
  const name = worded(property)
  return sharedAs(name)?.role ?? (NAME.test(name) ? name : undefined)
}

// -- Decisions. --

interface Group extends Omit<Decision, 'name' | 'choices' | 'isPlain'> { role: Role | undefined; readonly own: string | undefined; readonly choices: [Choice, ...Choice[]] }

/** `staying` are the custom properties that keep their names in the sheet, `screen` is what lengths grow between, and `nameOf` tells what a custom property is called in a foundation. */
export function decisionsOf(made: readonly Choice[], roles: ReadonlyMap<Choice, Role>, staying: Iterable<string>, screen: Span, nameOf: (property: string) => string | undefined = spelled): { readonly decisions: readonly Decision[]; readonly stay: readonly Stays[] } {
  const all: Group[] = [], byValue = new Map<string, Group>(), others = new Map<string, Group>()
  // The same colour can be written as oklch() in one place and in hex in another.
  const valueIn = ({ sort, light, dark }: Choice) => JSON.stringify([sort, textOf(light), dark && textOf(dark)])
  const begin = (c: Choice, role: Role | undefined): Group => { const group: Group = { sort: c.sort, light: c.light, dark: c.dark, role, own: c.own, choices: [c] }; all.push(group); return group }
  /** Letters on the accent have a reason of their own to be white. */
  const joins = (c: Choice) => BY_VALUE.has(c.sort) && roles.get(c) !== 'accent.ink'

  for (const c of made.filter(c => c.own !== undefined).sort((a, b) => Number(a.idle) - Number(b.idle))) {
    const group = begin(c, roles.get(c)), same = byValue.get(valueIn(c))
    if (!same || (group.role && !same.role)) byValue.set(valueIn(c), group)
  }
  const written = made.filter(c => c.own === undefined)
  for (const c of [...written.filter(c => roles.has(c)), ...written.filter(c => !roles.has(c))]) {
    const role = roles.get(c), key = role ? `${c.sort} ${role}` : valueIn(c), same = joins(c) ? byValue.get(valueIn(c)) : undefined, group = same && (!role || !same.role || same.role === role) ? same : others.get(key)
    // What the page writes out once more is called what a foundation of ours calls it.
    if (group) { if (!group.choices[0].by.some(isOurs)) group.role ??= role; group.choices.push(c); continue }
    const fresh = begin(c, role)
    others.set(key, fresh)
    if (joins(c)) byValue.set(valueIn(c), fresh)
  }

  const stay: Stays[] = [], isWorn = ({ sort, worn }: Choice) => worn.some(w => w.by.shown && ((sort !== 'size' && sort !== 'weight') || w.by.chars > 0))
  // A change of these would show nowhere, so they go on where they stand. One whose value is written out as well is the name for that.
  const idle = new Set(all.filter(({ choices }) => choices.every(c => c.idle)))
  const decided = all.filter(group => {
    const { role, own, sort, choices } = group
    if (idle.has(group)) return false
    const worn = choices.some(isWorn), drawn = sort === 'colour' && choices.every(c => c.places.every(p => p.region.kind === 'paint'))
    if (role || own || (worn && choices.length >= (drawn ? IN_DRAWINGS : PLACES[sort]))) return true
    for (const { places } of choices) for (const { text } of places) stay.push({ what: text, sort, why: worn ? ONCE : ELSEWHERE })
    return false
  })

  // The roles come first, then the words of the author, then plain ones.
  const taken = new Set([...staying, ...[...idle].flatMap(g => g.own ?? []), ...RESERVED.map(cssName)]), names = new Map<Group, string>()
  const name = (group: Group, wanted: string | undefined) => { if (wanted === undefined || names.has(group) || taken.has(cssName(wanted))) return; taken.add(cssName(wanted)); names.set(group, wanted) }
  // What went out from here says the screen, too.
  for (const g of decided) if (g.own === cssName(SCREEN) && g.light.kind === 'number' && g.light.narrow === screen.narrow && g.light.wide === screen.wide) names.set(g, SCREEN)
  for (const g of decided) name(g, g.role)
  const numbered = (group: Group, stem: string) => { for (let n = 1; !names.has(group); n++) name(group, n === 1 ? stem : `${stem}.${n}`) }
  for (const g of decided) { const own = g.own === undefined ? undefined : nameOf(g.own); if (own !== undefined) numbered(g, own) }
  const isTold = new Set(names.keys())
  // Of colours, those that let nothing through come before the others.
  const size = ({ light }: Group) => (light.kind === 'number' ? light.wide : light.kind === 'colour' ? 1 - light.colour.a : 0)
  for (const [sort, list] of Map.groupBy(decided, g => g.sort)) {
    list.sort((a, b) => (sort === 'size' ? size(b) - size(a) : size(a) - size(b))).forEach((g, i) => {
      if (RANKED.has(sort)) name(g, `${PLAIN[sort]}.${i + 1}`)
      numbered(g, looksOf(g))
    })
  }
  return { decisions: [...names].map(([group, name]) => ({ name, sort: group.sort, light: group.light, dark: group.dark, choices: group.choices, isPlain: !isTold.has(group) })), stay }
}
