// Tokens as the lines of a foundation. What a file says by a reference stays a
// relation, a token of several values becomes a line for each of them, and what
// is said of a token goes with its line.
import { cssName } from '../css.ts'
import type { Browser } from '../eyes/browser.ts'
import type { Span } from '../expression.ts'
import { type Facet, isFacet, NAME } from '../foundation.ts'
import { termsOf } from '../syntax.ts'
import { USUAL_SCREEN } from '../values.ts'
import { askedAt, type Comes } from './ask.ts'
import { courseOf, type Gone } from './course.ts'
import { PLAIN, plainName, RESERVED, spelled, worded } from './decisions.ts'
import type { Sort } from './decides.ts'
import type { Line } from './draft.ts'
import { isBranch, isList, type Json, type Token } from './dtcg.ts'
import { FACET } from './lines.ts'
import { madeBeside, type Ours, widened } from './ours.ts'
import { type Leave, OTHER, type Part, type Parts, pathOf } from './parts.ts'
import type { Itself } from './told.ts'
import { same, textOf, tried, valueOf } from './value.ts'
import { clampsIn, endsOf, type Stop, widthsBetween } from './widths.ts'

export const calledIn = ({ token, end }: Part): string => (end === undefined ? pathOf(token) : `${pathOf(token)} (${end})`)

/** What a part comes to, and as which sort. */
interface Come extends Pick<Gone, 'light' | 'went'> { readonly sort: Sort }
/** What the line of a part is called. Several can get the same name here. */
export type Naming = (part: Part, come: Pick<Come, 'sort' | 'light'>) => string

/** Words as a name. What does not begin with a letter gets the word for its sort before it, and what has no letter of a name is called by its look. */
export function nameFrom(words: readonly string[], { sort, light }: Pick<Come, 'sort' | 'light'>): string {
  const whole = words.join('.'), name = spelled(whole)
  if (name !== undefined) return name
  const rest = worded(whole), longer = `${PLAIN[sort]}.${rest}`
  return rest && NAME.test(longer) ? longer : plainName(sort, light)
}

/** The parts as CSS writes them, but for those that it has no words for. */
function textsOf(parts: Parts, leave: Leave): (readonly [Part, string])[] {
  return [...parts.all.values()].flatMap(part => {
    const { is, why } = tried(() => parts.css(part.sorts[0], part.json))
    if (is === undefined) leave(calledIn(part), why ?? '')
    return is === undefined ? [] : [[part, is] as const]
  })
}

/** What a part comes to on screens of these widths, as the first sort that it can be. */
function comeOf(part: Part, text: string, at: (width: number) => Comes, widths: readonly number[], leave: Leave): Come | undefined {
  const whys: string[] = []
  for (const sort of part.sorts) {
    const { is, why } = tried(() => widths.flatMap(width => valueOf(sort, text, at(width)) ?? []))
    if (why !== undefined) whys.push(why)
    if (is?.length !== widths.length) continue
    const ran = courseOf(is, widths, undefined)
    if (!ran.is) { leave(calledIn(part), ran.why); return undefined }
    const { went } = ran.is, light = widened(ran.is.light, part.beside)
    // Our own files say themselves how a length grows.
    return { sort, light, went: light === ran.is.light ? went : [] }
  }
  leave(calledIn(part), whys[0] ?? OTHER)
  return undefined
}

/** How a shadow is made, where one of its parts is a token. */
function castOf(parts: Parts, json: Json, names: ReadonlyMap<string, string>, comes: Comes): string | undefined {
  const [layer, more] = isList(json) ? json : [json], { offsetX, offsetY, blur, color } = isBranch(layer) && !more ? layer : {}
  const all = ([['space', offsetX], ['space', offsetY], ['space', blur], ['colour', color]] as const).map(([sort, one]) => {
    const token = one === undefined ? undefined : parts.whole(one), said = token && names.get(pathOf(token))
    return { said, text: said ?? (one === undefined ? undefined : tried(() => { const value = valueOf(sort, parts.css(sort, one), comes); return value && textOf(value) }).is) }
  })
  return all.some(one => one.said) && all.every(one => one.text) ? `shadow(${all.map(one => one.text).join(', ')})` : undefined
}

export interface Held {
  readonly line: Line
  readonly part: Part
  /** Its value as CSS writes it, in the light and in the dark. */
  readonly from: Itself['from']
  /** What it was on every screen that was asked for, where it is a length in px. */
  readonly went: readonly Stop[]
}
export interface Lines { readonly held: readonly Held[]; /** The two widths that its lengths grow between. */ readonly screen: Span }

/** The lines that the tokens for the light make, with the values that they have in the dark. */
export async function linesOfTokens(browser: Browser, day: Parts, night: Parts | undefined, nameOf: Naming, ours: Ours | undefined, leave: Leave): Promise<Lines> {
  const texts = new Map([day, ...(night ? [night] : [])].flatMap(parts => textsOf(parts, leave))), all = [...texts.values()]
  const screen = await endsOf(browser, all.flatMap(text => clampsIn(text, termsOf(text)))) ?? USUAL_SCREEN
  // A window is whole px wide. On these two every length has come to its end.
  const narrow = Math.floor(screen.narrow), wide = Math.ceil(screen.wide), widths = [narrow, ...widthsBetween([], narrow, wide), wide], at = await askedAt(browser, all, widths)
  const comesIn = (parts: Parts) => new Map([...parts.all].flatMap(([key, part]) => {
    const text = texts.get(part), come = text === undefined ? undefined : comeOf(part, text, at, widths, leave)
    // One that does not wait has decided nothing.
    return text === undefined || !come || (part.end === 'delay' && come.light.kind === 'number' && come.light.wide === 0) ? [] : [[key, { part, text, ...come }] as const]
  }))
  const light = comesIn(day), dark = night && comesIn(night)

  // One name for each. In CSS a full stop and a hyphen are the same.
  const taken = new Set(RESERVED.map(cssName)), names = new Map([...light].map(([key, one]) => {
    const stem = nameOf(one.part, one)
    let name = stem
    for (let n = 2; taken.has(cssName(name)); n++) name = `${stem}.${n}`
    taken.add(cssName(name))
    return [key, name] as const
  }))
  const madeIn = (parts: Parts, { of, json, beside }: Part, sort: Sort) => (of !== undefined ? names.get(of) : madeBeside(beside) ?? (sort === 'shadow' ? castOf(parts, json, names, at(wide)) : undefined))

  const described = new Set<Token>()
  return { screen, held: [...light].map(([key, { part, text, sort, light: value, went }]): Held => {
    const other = dark?.get(key), { token } = part, [first = ''] = token.path, made = madeIn(day, part, sort), madeDark = other && night && madeIn(night, other.part, other.sort)
    const inLight = made ?? textOf(value), inDark = other && (madeDark ?? textOf(other.light)), facet: Facet = ours && isFacet(first) ? first : FACET[sort], because = described.has(token) ? undefined : token.note?.replace(/\s+/g, ' ').trim()
    described.add(token)
    return { part, went, from: [text, ...(other ? [other.text] : [])].map(one => [one, at(wide)] as const), line: {
      name: names.get(key) ?? key, facet, light: value, dark: other && !same(other.light, value) ? other.light : undefined,
      made: made ?? madeDark ? { light: inLight, dark: inDark === inLight ? undefined : inDark } : undefined, because: because || undefined,
    } }
  }) }
}
