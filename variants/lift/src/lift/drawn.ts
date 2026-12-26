// Lays a page out on each screen, and reads what its style sheets came to there.
import { compose } from '../compose.ts'
import { MARK } from '../expand.ts'
import type { Browser } from '../eyes/browser.ts'
import { draw, type Drawing, type Frame, type Seen } from '../eyes/look.ts'
import type { Pixels } from '../eyes/png.ts'
import { readFrame } from '../frames.ts'
import { pageOf } from '../tree.ts'
import { USUAL_SCREEN } from '../values.ts'
import { ask, kinds, register, taken, tries } from './ask.ts'
import type { Reading, Readings } from './choices.ts'
import { isPaint, namesIn, WATCHED } from './decides.ts'
import { type Region, regionsOf, type Statement, statementsOf } from './places.ts'
import { deep, termsOf } from './syntax.ts'
import { markOf, wear } from './won.ts'

/** What the style sheets of a page say, as far as the browser takes it. */
export interface Sheets {
  readonly source: string
  readonly regions: readonly Region[]
  readonly said: readonly Statement[]
  /** Every custom property that is written or read in them. */
  readonly own: ReadonlySet<string>
  /** Every property that decides how an element looks. */
  readonly watched: readonly string[]
}

/** Whether it is a custom property. */
export const isOwn = (property: string): boolean => property.startsWith('--')

export async function sheetsOf(browser: Browser, source: string): Promise<Sheets> {
  const regions = regionsOf(pageOf(source), source), all = statementsOf(regions), takes = await taken(browser, all), said = all.filter((_, i) => takes[i])
  return {
    source, regions, said,
    own: new Set(regions.flatMap(r => r.declarations.flatMap(d => [...(isOwn(d.property) ? [d.property] : []), ...namesIn(d.terms)]))),
    watched: [...new Set([...WATCHED, ...said.flatMap(s => s.covers)])].filter(p => !isOwn(p)),
  }
}

const { narrow, wide } = USUAL_SCREEN
/** The two screens that a range runs between, and the wide one in the dark where the page can be another one there. */
export const framesFor = (inTheDark: boolean): readonly Frame[] => [`${narrow}`, `${wide}`, ...(inTheDark ? [`${wide} dark`] : [])].flatMap(text => readFrame(text) ?? [])
export const SCREENS = `${narrow}px..${wide}px`

/** What came of a page on each screen, in their order. */
export interface Laid<T> {
  readonly seen: readonly Seen[]
  readonly pixels: readonly Pixels[]
  readonly read: readonly T[]
  readonly scheme: string
  /** Addresses that the page asked for. */
  readonly refused: readonly string[]
}

/** Draws a page on each of these screens, and reads it there. `knows` are custom properties that the browser is told of before. */
export async function laid<T>(browser: Browser, page: { readonly html: string; readonly css: string; readonly lang: string }, frames: readonly Frame[], knows: readonly PropertyDefinition[], reads: (drawing: Drawing, frame: Frame) => Promise<T>): Promise<Laid<T>> {
  const drawing = await draw(browser, compose({ ...page, parts: [], assets: new Map() }).drawn), seen: Seen[] = [], pixels: Pixels[] = [], read: T[] = []
  try {
    await drawing.run(register, knows)
    for (const frame of frames) { seen.push(await drawing.see(frame)); pixels.push(await drawing.pixels()); read.push(await reads(drawing, frame)) }
    return { seen, pixels, read, scheme: await drawing.run(() => getComputedStyle(document.documentElement).colorScheme), refused: drawing.refused }
  } finally { await drawing.close() }
}

/** What the browser has to be told of before it reads these sheets. */
export const marksOf = ({ own, watched }: Sheets): PropertyDefinition[] => [...tries, ...[...watched, ...own].map(property => ({ name: markOf(property), syntax: '*', inherits: false }))]

/** A text, and each part of it where it has several. */
const partsOf = (text: string): string[] => { const terms = termsOf(text); return terms.length > 1 ? [text, ...terms.map(t => text.slice(t.from, t.to))] : [text] }

/** Reads a page with its marks as it is laid out now. */
export async function readingOf(drawing: Drawing, { width }: Frame, { said, own, watched }: Sheets): Promise<Reading> {
  const { wearers, rooted, held } = await drawing.run(wear, MARK, watched, [...own])
  const texts = [...new Set([
    ...Object.values(rooted).flatMap(partsOf),
    ...said.flatMap(({ region, declaration, places }) => (isOwn(declaration.property)
      ? [...deep(declaration.terms)].filter(isPaint).map(t => region.text.slice(t.from, t.to))
      : places.flatMap(p => (p.names.length ? [] : partsOf(p.text))))),
  ])]
  const come = await drawing.run(ask, texts, kinds), known = new Map(texts.map((text, i) => [text, come[i]] as const))
  return {
    width, wearers: new Map(wearers.map(w => [w.id, w])), rooted, held,
    comes(text) { const is = known.get(text); if (!is) throw new Error(`the browser was not asked about ${text}`); return is },
  }
}

export function readingsOf([first, second, ...more]: readonly Reading[]): Readings {
  if (!first || !second) throw new Error('a page is read on two screens at least')
  return [first, second, ...more]
}
