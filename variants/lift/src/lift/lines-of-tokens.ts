// Tokens as the lines of a foundation. What a file says by a reference stays a
// relation, a token of several values becomes a line for each of them, and what
// is said of a token goes with its line.
import { cssName } from '../css.ts'
import type { Browser } from '../eyes/browser.ts'
import type { Value } from '../expression.ts'
import { type Facet, isFacet, NAME } from '../foundation.ts'
import { askedAlone, type Comes } from './ask.ts'
import { PLAIN, RESERVED, spelled, worded } from './decisions.ts'
import type { Sort } from './decides.ts'
import type { Line } from './draft.ts'
import { isBranch, isList, type Json, type Token } from './dtcg.ts'
import { FACET } from './lines.ts'
import { madeBeside, type Ours, widened } from './ours.ts'
import { type Leave, type Part, type Parts, pathOf } from './parts.ts'
import { same, textOf, tried, valueOf } from './value.ts'

export const calledIn = ({ token, end }: Part): string => (end === undefined ? pathOf(token) : `${pathOf(token)} (${end})`)

/** The path of a token as a name. One that does not begin with a letter gets the word for what it is before it. */
function nameOf(path: readonly string[], sort: Sort): string {
  const whole = path.filter(name => name !== '$root').join('.'), name = spelled(whole)
  if (name !== undefined) return name
  const longer = [PLAIN[sort], worded(whole)].filter(Boolean).join('.')
  return NAME.test(longer) ? longer : PLAIN[sort]
}
/** One name for each part. In CSS a full stop and a hyphen are the same. */
function namesFor(parts: Parts, ours: Ours | undefined): ReadonlyMap<string, string> {
  const taken = new Set(RESERVED.map(cssName))
  return new Map([...parts.all].map(([key, { token: { path }, end, sorts: [sort] }]) => {
    // Our own files put each name under its facet, and say at their head which of them have full stops.
    const [facet = '', ...rest] = path, own = nameOf(ours && isFacet(facet) && rest.length ? rest : path, sort), stem = end === undefined ? ours?.names.get(cssName(own)) ?? own : `${own}.${end}`
    let name = stem
    for (let n = 2; taken.has(cssName(name)); n++) name = `${stem}.${n}`
    taken.add(cssName(name))
    return [key, name] as const
  }))
}

/** The parts as CSS writes them, but for those that it has no words for. */
function textsOf(parts: Parts, leave: Leave): (readonly [Part, string])[] {
  return [...parts.all.values()].flatMap(part => {
    const { is, why } = tried(() => parts.css(part.sorts[0], part.json))
    if (is === undefined) leave(calledIn(part), why ?? '')
    return is === undefined ? [] : [[part, is] as const]
  })
}

interface Told { readonly value: Value; readonly sort: Sort; readonly made: string | undefined }
interface Setting { readonly names: ReadonlyMap<string, string>; readonly texts: ReadonlyMap<Part, string>; readonly comes: Comes; readonly leave: Leave }

/** How a shadow is made, where one of its parts is a token. */
function castOf(parts: Parts, json: Json, { names, comes }: Setting): string | undefined {
  const [layer, more] = isList(json) ? json : [json], { offsetX, offsetY, blur, color } = isBranch(layer) && !more ? layer : {}
  const all = ([['space', offsetX], ['space', offsetY], ['space', blur], ['colour', color]] as const).map(([sort, one]) => {
    const token = one === undefined ? undefined : parts.whole(one), said = token && names.get(pathOf(token))
    return { said, text: said ?? (one === undefined ? undefined : tried(() => { const value = valueOf(sort, parts.css(sort, one), comes); return value && textOf(value) }).is) }
  })
  return all.some(one => one.said) && all.every(one => one.text) ? `shadow(${all.map(one => one.text).join(', ')})` : undefined
}
/** What a part comes to as the first sort that it can be. */
function toldOf(parts: Parts, part: Part, setting: Setting): Told | undefined {
  const { names, texts, comes, leave } = setting, text = texts.get(part), whys: string[] = []
  if (text === undefined) return undefined
  for (const sort of part.sorts) {
    const { is, why } = tried(() => valueOf(sort, text, comes))
    if (is) return { value: widened(is, part.beside), sort, made: part.of === undefined ? madeBeside(part.beside) ?? (sort === 'shadow' ? castOf(parts, part.json, setting) : undefined) : names.get(part.of) }
    if (why !== undefined) whys.push(why)
  }
  leave(calledIn(part), whys[0] ?? 'their value is not one that their $type has')
  return undefined
}

export interface Lines {
  readonly held: ReadonlyMap<Line, Part>
  /** Each part as CSS writes it. */
  readonly texts: ReadonlyMap<Part, string>
}
/** The lines that the tokens for the light make, with the values that they have in the dark. */
export async function linesOfTokens(browser: Browser, day: Parts, night: Parts | undefined, ours: Ours | undefined, leave: Leave): Promise<Lines> {
  const texts = new Map([day, ...(night ? [night] : [])].flatMap(parts => textsOf(parts, leave))), names = namesFor(day, ours), setting = { names, texts, comes: await askedAlone(browser, [...texts.values()]), leave }
  const held = new Map<Line, Part>(), described = new Set<Token>()
  for (const [key, part] of day.all) {
    const told = toldOf(day, part, setting), after = night?.all.get(key), other = after && night ? toldOf(night, after, setting) : undefined, { token: { path: [first = ''], note } } = part
    // One that does not wait has decided nothing.
    if (!told || (part.end === 'delay' && told.value.kind === 'number' && told.value.wide === 0)) continue
    const light = told.made ?? textOf(told.value), dark = other && (other.made ?? textOf(other.value)), facet: Facet = ours && isFacet(first) ? first : FACET[told.sort]
    held.set({
      name: names.get(key) ?? key, facet, light: told.value, dark: other && !same(other.value, told.value) ? other.value : undefined,
      made: told.made ?? other?.made ? { light, dark: dark === light ? undefined : dark } : undefined,
      because: described.has(part.token) ? undefined : note?.replace(/\s+/g, ' ').trim() || undefined,
    }, part)
    described.add(part.token)
  }
  return { held, texts }
}
