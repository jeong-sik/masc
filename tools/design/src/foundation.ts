// The foundation of a design, one decision a line:
//
//   foundation october-clay
//   screen = 390px..1440px
//   colour
//     paper = oklch(0.96 0.004 174) | dark: oklch(0.2 0.01 50)  because 백자의 흰색
//     glaze = clear(oklch(0.46 0.13 262), paper, 4.5)           because 청화 안료
//   type
//     title.face = "Gowun Batang", serif
//   scale
//     text.size  = 16px..18px
//     title.size = text.size * 3.2                              because 제목이 먼저 읽힌다
//   keep area(glaze) <= 4%                                      because 청화는 아껴 쓴다
//
// A definition gives a name its value, often from other names. It stands under
// the facet it belongs to, so that one design can take the colours or the type
// of another. A promise says what every drawing keeps, and is checked against
// what was drawn. Both can say why. This module reads the text, and `values`
// computes what the names come to, in an order that it is given. Which order
// that is, and whether a name is missing or the names run in a circle, the
// add-on decides with its proven code, and `order` on the command line.
import { type Expression, namesIn, readValue, Refusal, refuse, tokens, type Unit } from './expression.ts'
import { fits, type Share, written } from './share.ts'

/**
 * The parts that a design can take from another one. The sizes of words are
 * not with their faces: a layout is made of its sizes and spaces, and keeps
 * them when it takes the letters of another.
 */
export const FACETS = ['colour', 'type', 'scale', 'space', 'shape', 'motion'] as const
export type Facet = (typeof FACETS)[number]

export interface Definition {
  readonly name: string
  /** None for the screen, which belongs to the whole. */
  readonly facet: Facet | undefined
  readonly line: number
  readonly value: Expression
  readonly dark: Expression | undefined
  readonly because: string | undefined
  /** The value as it was written. */
  readonly text: string
}

const COMPARISONS = ['<=', '>=', '='] as const
type Comparison = (typeof COMPARISONS)[number]

/** What a promise counts or measures, in the drawing or among the values. */
const MEASURES = {
  contrast: 2, area: 1, sizes: 0, weights: 0, faces: 0, hues: 0, radius: 0, shadows: 0,
  smallest: 0, line: 0, lead: 0, edges: 0, boxes: 0, nest: 0, touch: 0, motion: 0, screens: 0,
} as const satisfies Record<string, number>
export type Measure = keyof typeof MEASURES

/** What a measure is told in. The others are plain numbers. */
const TOLD_IN: Partial<Record<Measure, Unit>> = { area: '%', smallest: 'px', touch: 'px', radius: 'px', motion: 'ms' }

/** What a line that begins with "keep" promises. */
export interface Keep {
  readonly line: number
  readonly measure: Measure
  readonly of: readonly string[]
  readonly comparison: Comparison
  readonly low: number
  readonly high: number
  readonly unit: Unit
  readonly because: string | undefined
  readonly text: string
}

/** The facet whose decisions a promise watches over. */
const WATCHES = {
  contrast: 'colour', area: 'colour', hues: 'colour',
  weights: 'type', faces: 'type', lead: 'type',
  sizes: 'scale', smallest: 'scale', line: 'scale',
  edges: 'space', boxes: 'space', nest: 'space', touch: 'space', screens: 'space',
  radius: 'shape', shadows: 'shape', motion: 'motion',
} as const satisfies Record<Measure, Facet>

/** Where a line stands: above the headings, under a facet, or among the promises that watch one. */
export type Sort = 'top' | Facet | 'keep' | `keep ${Facet}`

/** One line as it was written. A line that cannot be read says why, and keeps its place. */
export interface Row {
  readonly line: number
  /** The name that it decides, or what a promise is about: `keep contrast(ink, paper)`. */
  readonly key: string
  readonly sort: Sort
  readonly text: string
  readonly made: Definition | Keep | undefined
  readonly wrong: string | undefined
}

export interface Foundation {
  readonly name: string
  readonly about: string | undefined
  readonly definitions: readonly Definition[]
  readonly promises: readonly Keep[]
}

export interface Problem { readonly line: number; readonly why: string }
export type Read<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly problems: readonly Problem[] }

/** What a line can decide. */
export const NAME = /^[a-z][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)*$/
/** A name as CSS can have it, without its dots. */
export const dashed = (name: string): string => name.replaceAll('.', '-')
/** The one name that belongs to no facet: the screens that ranges run between. */
export const SCREEN = 'screen'
export const isFacet = (word: string): word is Facet => FACETS.some(f => f === word)
const isMeasure = (word: string): word is Measure => Object.hasOwn(MEASURES, word)

/** What stands before the word because, and what after it. */
export function splitReason(text: string): [string, string | undefined] {
  const at = text.search(/\sbecause\s/)
  return at < 0 ? [text.trim(), undefined] : [text.slice(0, at).trim(), text.slice(at).trim().slice('because'.length).trim()]
}

function definition(name: string, rest: string, line: number, facet: Facet | undefined): Definition {
  if (!NAME.test(name)) return refuse(`"${name}" is not a name. Use lower-case letters, digits, hyphens and dots`)
  if (!facet && name !== SCREEN) return refuse(`write ${name} under the facet it belongs to: a line that says ${FACETS.join(', ')}`)
  const [text, because] = splitReason(rest)
  const [light = '', ...others] = text.split('|')
  if (others.length > 1) return refuse('give one value for the dark')
  const dark = others[0]?.trim()
  if (dark !== undefined && !dark.startsWith('dark:')) return refuse('after "|" comes "dark: value"')
  const read = (value: string) => readValue(value, facet === 'type')
  return { name, facet: name === SCREEN ? undefined : facet, line, value: read(light), dark: dark === undefined ? undefined : read(dark.slice('dark:'.length)), because, text }
}

/** A bound as it is compared. A share of the picture is written in percent. */
export const boundOf = (measure: Measure, value: number): Share => { const [parts, whole] = written(value); return [parts, measure === 'area' ? whole * 100 : whole] }

const PROMISE = /^([a-z]+)\s*(?:\(([^)]*)\))?\s*(<=|>=|=|in)\s*(.+)$/

function promise(rest: string, line: number): Keep {
  const [text, because] = splitReason(rest)
  const m = PROMISE.exec(text)
  if (!m) return refuse('write a promise as "keep measure <= bound"')
  const [, measure = '', inside, relation = '', bound = ''] = m
  if (!isMeasure(measure)) return refuse(`"${measure}" is not measured. Use one of ${Object.keys(MEASURES).join(', ')}`)
  const of = inside === undefined ? [] : inside.split(',').map(s => s.trim()).filter(Boolean)
  if (of.length !== MEASURES[measure]) return refuse(`${measure} takes ${MEASURES[measure]} names`)
  const parts = bound.split('..').map(part => {
    const [token, extra] = tokens(part)
    return token?.kind === 'number' && !extra ? token : refuse('the bound of a promise is a number')
  })
  const [low, high] = parts, unit = TOLD_IN[measure] ?? ''
  if (!low || parts.length > 2) return refuse('the bound is one number, or two as in "30..42"')
  if (measure === 'area' && parts.some(part => part.unit !== '%')) return refuse('write a share of the picture in %, as in 4%')
  if (parts.some(part => part.unit !== '' && part.unit !== unit)) return refuse(unit ? `${measure} is told in ${unit}` : `${measure} is a number without a unit`)
  if (parts.some(part => !fits(boundOf(measure, part.value)))) return refuse('the bound has more digits than can be compared; seven are enough')
  if (relation === 'in') {
    if (!high) return refuse('after "in" come two numbers, as in "30..42"')
    if (high.value < low.value) return refuse('the lower bound comes first, as in "30..42"')
    return { line, measure, of, comparison: '=', low: low.value, high: high.value, unit, because, text }
  }
  if (high) return refuse('use "in" for two bounds')
  const comparison = COMPARISONS.find(c => c === relation)!
  return {
    line, measure, of, comparison, unit, because, text,
    low: comparison === '<=' ? -Infinity : low.value,
    high: comparison === '>=' ? Infinity : low.value,
  }
}

/** What a promise is about. A foundation makes one promise about a thing. */
const keyOf = ({ measure, of }: Pick<Keep, 'measure' | 'of'>) => `keep ${measure}${of.length ? `(${of.join(', ')})` : ''}`
const isPromise = (made: Definition | Keep): made is Keep => 'measure' in made
export const sortOf = (made: Definition | Keep): Sort => (isPromise(made) ? `keep ${WATCHES[made.measure]}` : made.facet ?? 'top')

const attempt = <T>(work: () => T): { readonly made: T; readonly wrong: undefined } | { readonly made: undefined; readonly wrong: string } => {
  try { return { made: work(), wrong: undefined } }
  catch (problem) { if (problem instanceof Refusal) return { made: undefined, wrong: problem.message }; throw problem }
}

/** One line that decides or promises something, under the heading that it stands. */
export function readRow(text: string, line: number, facet: Facet | undefined): Row {
  if (/^keep\s/.test(text)) {
    const { made, wrong } = attempt(() => promise(text.slice('keep'.length).trim(), line))
    return made ? { line, key: keyOf(made), sort: sortOf(made), text, made, wrong } : { line, key: text, sort: 'keep', text, made, wrong }
  }
  const at = text.indexOf('='), key = text.slice(0, at).trim()
  const { made, wrong } = attempt(() => (at < 0 ? refuse('expected "name = value" or "keep promise"') : definition(key, text.slice(at + 1), line, facet)))
  return { line, key: at < 0 || !NAME.test(key) ? text : key, sort: made ? sortOf(made) : facet ?? 'top', text, made, wrong }
}

/** The lines of a text that say something, each with its number. Blank ones and comments do not. */
export function* linesIn(source: string): Generator<{ readonly text: string; readonly line: number }> {
  for (const [index, raw] of source.split(/\r?\n/).entries()) {
    const text = raw.trim().replace(/\s+/g, ' ')
    if (text && !text.startsWith('//')) yield { text, line: index + 1 }
  }
}

export interface Rows { readonly name: string; readonly about: string | undefined; readonly rows: readonly Row[] }

/** Reads the whole text, line by line. Undefined when it does not begin as a foundation does. */
export function readRows(source: string): Rows | undefined {
  const [begin, ...lines] = linesIn(source), [, name, about] = /^foundation\s+(\S+)(?:\s+"([^"]*)")?$/.exec(begin?.text ?? '') ?? []
  if (name === undefined || !NAME.test(name)) return undefined
  const rows: Row[] = [], first = new Map<string, Row>()
  let facet: Facet | undefined
  for (const { text, line } of lines) {
    // A heading is no row.
    if (isFacet(text)) facet = text
    else rows.push(readRow(text, line, facet))
  }
  return { name, about, rows: rows.map(row => {
    const said = NAME.test(row.key) ? dashed(row.key) : row.key, earlier = first.get(said)
    if (earlier && !row.wrong) return { ...row, made: undefined, wrong: earlier.key === row.key ? `${row.key} is already decided on line ${earlier.line}` : `in CSS ${row.key} is the same name as ${earlier.key} on line ${earlier.line}` }
    first.set(said, row)
    return row
  }) }
}

/** What every foundation begins with. */
export const BEGIN = 'begin with a line that says "foundation" and a name, such as: foundation october-clay'

/** What the rows come to, or every one of them that is wrong. */
export function foundationOf({ name, about, rows }: Rows): Read<Foundation> {
  const problems = rows.flatMap(({ line, wrong }) => (wrong === undefined ? [] : [{ line, why: wrong }]))
  if (problems.length) return { ok: false, problems }
  const made = rows.flatMap(({ made }) => made ?? [])
  return { ok: true, value: { name, about, definitions: made.filter((m): m is Definition => !isPromise(m)), promises: made.filter(isPromise) } }
}

export function readFoundation(source: string): Read<Foundation> {
  const read = readRows(source)
  return read ? foundationOf(read) : { ok: false, problems: [{ line: 1, why: BEGIN }] }
}

// -- What a name needs. --

export interface Need { readonly name: string; readonly needs: readonly string[] }
/** The names that a value is made of, or that a promise is about. */
export const needsOf = (made: Definition | Keep): string[] => [...new Set(isPromise(made) ? made.of : [...namesIn(made.value), ...namesIn(made.dark)])]
/** Every name with the names its value is made of, in the order written. */
export const needs = ({ definitions }: Foundation): Need[] => definitions.map(d => ({ name: d.name, needs: needsOf(d) }))

export type Order =
  | { readonly kind: 'ordered'; readonly names: readonly string[] }
  | { readonly kind: 'missing'; readonly name: string; readonly wanted: string }
  | { readonly kind: 'circle'; readonly names: readonly string[] }
