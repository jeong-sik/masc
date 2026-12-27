// Lays a page out on each screen, and reads what its style sheets came to there.
import { facesIn } from '../carry/fonts.ts'
import { compose } from '../compose.ts'
import { MARK } from '../expand.ts'
import type { Browser } from '../eyes/browser.ts'
import { asWritten, draw, type Drawing, type Frame, type Seen } from '../eyes/look.ts'
import type { Pixels } from '../eyes/png.ts'
import type { Span } from '../expression.ts'
import { nameOf, readFrame } from '../frames.ts'
import { type Declaration, deep } from '../syntax.ts'
import { pageOf } from '../tree.ts'
import { USUAL_SCREEN } from '../values.ts'
import { ask, comesFrom, kinds, register, taken, tries, withParts } from './ask.ts'
import { isPaint, namesIn, WATCHED } from './decides.ts'
import { isOurs, type Region, regionsOf, type Statement, statementsOf } from './places.ts'
import type { Reading, Readings } from './readings.ts'
import { screenOf, widthsBetween } from './widths.ts'
import { markOf, wear } from './won.ts'

/** What the style sheets of a page say, as far as the browser takes it. */
export interface Sheets {
  readonly source: string
  readonly regions: readonly Region[]
  readonly said: readonly Statement[]
  /** Every custom property that is written or read in them. */
  readonly own: ReadonlySet<string>
  /** Of these, the ones that a rule styles something with, by themselves or through others, and all that a foundation of ours holds. */
  readonly used: ReadonlySet<string>
  /** The fonts that the page has from here with other measures than their own, in lower case. */
  readonly levelled: ReadonlySet<string>
  /** Every property that decides how an element looks. */
  readonly watched: readonly string[]
  /** The two widths that its lengths grow between. */
  readonly screen: Span
}

/** Whether it is a custom property. */
export const isOwn = (property: string): boolean => property.startsWith('--')

/** The custom properties that all other ones are made of, straight or through each other. */
function reached(all: readonly Declaration[]): readonly string[] {
  const makes = Map.groupBy(all, d => d.property), used = new Set(all.flatMap(d => (isOwn(d.property) ? [] : namesIn(d.terms))))
  // What is added on the way is gone through as well.
  for (const property of used) for (const { terms } of makes.get(property) ?? []) for (const name of namesIn(terms)) used.add(name)
  return [...used]
}

export async function sheetsOf(browser: Browser, source: string): Promise<Sheets> {
  const regions = regionsOf(pageOf(source), source), all = statementsOf(regions), takes = await taken(browser, all), said = all.filter((_, i) => takes[i])
  return {
    source, regions, said,
    used: new Set([...reached(regions.flatMap(r => r.declarations)), ...said.filter(isOurs).map(s => s.declaration.property)]),
    own: new Set(regions.flatMap(r => r.declarations.flatMap(d => [...(isOwn(d.property) ? [d.property] : []), ...namesIn(d.terms)]))),
    levelled: new Set(facesIn(source).flatMap(({ family, isLevelled }) => (isLevelled ? [family.toLowerCase()] : []))),
    watched: [...new Set([...WATCHED, ...said.flatMap(s => s.covers)])].filter(p => !isOwn(p)),
    screen: await screenOf(browser, said),
  }
}

/** The screens to draw a page on. Each of them holds more than the lengths grow between, where that is another pair than the usual one. */
export interface Screens {
  /** A narrow one, a wide one, and the wide one in the dark where the page can be another one there. */
  readonly frames: readonly Frame[]
  /** Further ones in the light, where the page is laid out without a picture. */
  readonly between: readonly Frame[]
}
const frameOf = (width: number, dark = ''): Frame[] => { const frame = readFrame(`${width}${dark}`); return frame ? [frame] : [] }
export function screensFor({ said, screen }: Sheets, inTheDark: boolean): Screens {
  const narrow = Math.min(USUAL_SCREEN.narrow, Math.floor(screen.narrow)), wide = Math.max(USUAL_SCREEN.wide, Math.ceil(screen.wide))
  return { frames: [...frameOf(narrow), ...frameOf(wide), ...(inTheDark ? frameOf(wide, ' dark') : [])], between: widthsBetween(said, narrow, wide).flatMap(width => frameOf(width)) }
}

/** A page as it came out on one screen. */
export interface Shown {
  /** The screen, such as 1440 dark. */
  readonly at: string
  /** Of the whole page, which can go on where its picture ends. */
  readonly height: number
  readonly pixels: Pixels
}
/** What came of a page on each screen, in their order. */
export interface Laid<T> {
  readonly seen: readonly Seen[]
  readonly shown: readonly Shown[]
  readonly read: readonly T[]
  /** What was read on the screens in between. */
  readonly between: readonly T[]
  readonly scheme: string
  /** What would run in it, by its name or by its place. */
  readonly stilled: readonly string[]
  /** Addresses that the page asked for. */
  readonly refused: readonly string[]
}

/** Draws a page on each of these screens, and reads it there. `knows` are custom properties that the browser is told of before. */
export async function laid<T>(browser: Browser, page: { readonly html: string; readonly css: string; readonly lang: string }, { frames, between }: Screens, knows: readonly PropertyDefinition[], reads: (drawing: Drawing, frame: Frame) => Promise<T>): Promise<Laid<T>> {
  const { drawn, outside, stilled } = compose({ ...page, parts: [], assets: new Map() })
  const drawing = await draw(browser, drawn, { begins: page => page.run(register, knows) }), seen: Seen[] = [], shown: Shown[] = [], read: T[] = [], further: T[] = []
  try {
    for (const frame of frames) { const one = await drawing.see(frame); seen.push(one); shown.push({ at: nameOf(frame), height: one.facts.height, pixels: await drawing.pixels() }); read.push(await reads(drawing, frame)) }
    for (const frame of between) { await drawing.wants(frame); further.push(await reads(drawing, frame)) }
    return { seen, shown, read, between: further, stilled, scheme: await drawing.run(() => getComputedStyle(document.documentElement).colorScheme), refused: [...new Set([...outside.map(asWritten), ...drawing.refused])] }
  } finally { await drawing.close() }
}

/** What the browser has to be told of before it reads these sheets. */
export const marksOf = ({ own, watched }: Sheets): PropertyDefinition[] => [...tries, ...[...watched, ...own].map(property => ({ name: markOf(property), syntax: '*', inherits: false }))]

/** Those of these selectors that find the page itself, and nothing in it. Runs inside the page. */
function ofThePage(selectors: readonly string[]): string[] {
  const found = (selector: string) => { try { return [...document.querySelectorAll(selector)] } catch { return [] } }
  return selectors.filter(selector => { const all = found(selector); return all.length > 0 && all.every(e => e === document.documentElement || e === document.body) })
}

/** Reads a page with its marks as it is laid out now. */
export async function readingOf(drawing: Drawing, { width }: Frame, { said, own, watched }: Sheets): Promise<Reading> {
  const { wearers, rooted, held } = await drawing.run(wear, MARK, watched, [...own])
  const texts = [...new Set([
    ...Object.values(rooted).flatMap(withParts),
    ...said.flatMap(({ region, declaration, places }) => (isOwn(declaration.property)
      ? [...deep(declaration.terms)].filter(isPaint).map(t => region.text.slice(t.from, t.to))
      : places.flatMap(p => (p.names.length ? [] : withParts(p.text))))),
  ])]
  const rules = [...new Set(said.flatMap(({ declaration: { property, selectors: [selector, inner] } }) => (isOwn(property) && selector !== undefined && inner === undefined ? [selector] : [])))]
  return { width, wearers: new Map(wearers.map(w => [w.id, w])), rooted, held, comes: comesFrom(texts, await drawing.run(ask, texts, kinds)), whole: new Set(await drawing.run(ofThePage, rules)) }
}

/** What was read on the screens of a page, by what each of them is. */
export function readingsOf({ read: [narrow, wide, night], between }: Pick<Laid<Reading>, 'read' | 'between'>): Readings {
  if (!narrow || !wide) throw new Error('a page is read on two screens at least')
  return { narrow, between, wide, night }
}
