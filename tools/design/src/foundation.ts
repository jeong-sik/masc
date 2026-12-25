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
// what was drawn. Both can say why. This module reads the text and computes the
// values; which order the names come in, and whether one is missing or runs in
// a circle, is asked of `order`, so that the add-on decides it in one place.
import { type Colour, clear, contrast, fromHex, mix } from './colour.ts'

export type Unit = 'px' | 'em' | 'ms' | '%' | 'deg' | ''
const UNITS: readonly Unit[] = ['px', 'em', 'ms', '%', 'deg', '']

/** From the narrowest screen to the widest. Most values have one number twice. */
export interface Span { readonly kind: 'number'; readonly unit: Unit; readonly narrow: number; readonly wide: number }
export interface Paint { readonly kind: 'colour'; readonly colour: Colour }
export interface Face { readonly kind: 'face'; readonly families: readonly string[] }
export interface Curve { readonly kind: 'curve'; readonly points: readonly [number, number, number, number] }
export interface Shadow { readonly kind: 'shadow'; readonly x: Span; readonly y: Span; readonly blur: Span; readonly colour: Colour }
export type Value = Span | Paint | Face | Curve | Shadow
export type Kind = Value['kind']

type Expression =
  | { readonly kind: 'value'; readonly value: Value }
  | { readonly kind: 'name'; readonly name: string }
  | { readonly kind: 'sum'; readonly op: '+' | '-' | '*' | '/'; readonly left: Expression; readonly right: Expression }
  | { readonly kind: 'range'; readonly narrow: Expression; readonly wide: Expression }
  | { readonly kind: 'call'; readonly name: keyof typeof CALLS; readonly inputs: readonly Expression[] }

/** The functions whose inputs can be other names, and how many each takes. */
const CALLS = { mix: 3, alpha: 2, over: 3, clear: 3, shadow: 4 } as const
const isCall = (name: string): name is keyof typeof CALLS => Object.hasOwn(CALLS, name)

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

export const COMPARISONS = ['<=', '>=', '='] as const
export type Comparison = (typeof COMPARISONS)[number]

/** What a promise counts or measures, in the drawing or among the values. */
export const MEASURES = {
  contrast: 2, area: 1, sizes: 0, weights: 0, faces: 0, hues: 0, radius: 0, shadows: 0,
  smallest: 0, line: 0, lead: 0, edges: 0, boxes: 0, nest: 0, motion: 0, screens: 0,
} as const satisfies Record<string, number>
export type Measure = keyof typeof MEASURES

export interface Promise_ {
  readonly line: number
  readonly measure: Measure
  readonly of: readonly string[]
  readonly comparison: Comparison
  readonly low: number
  readonly high: number
  /** How many digits after the point a reading keeps: one more than the bound is written with. */
  readonly digits: number
  readonly unit: Unit
  readonly because: string | undefined
  readonly text: string
}

export interface Foundation {
  readonly name: string
  readonly about: string | undefined
  readonly definitions: readonly Definition[]
  readonly promises: readonly Promise_[]
}

export interface Problem { readonly line: number; readonly why: string }
export type Read<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly problems: readonly Problem[] }

class Refusal extends Error {}
const refuse = (why: string): never => { throw new Refusal(why) }

// -- Words of one line. --

type Token =
  | { readonly kind: 'number'; readonly value: number; readonly unit: Unit }
  | { readonly kind: 'word'; readonly text: string }
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'hex'; readonly text: string }
  | { readonly kind: 'mark'; readonly text: string }

const TOKEN = /\s*(?:(\.\.)|(#[0-9a-zA-Z]+)|(\d+(?:\.\d+)?|\.\d+)([a-zA-Z%]*)|([a-z][a-z0-9-]*(?:\.[a-z0-9][a-z0-9-]*)*)|"([^"]*)"|([-+*/(),|:]))/y

function tokens(text: string): Token[] {
  const found: Token[] = []
  TOKEN.lastIndex = 0
  while (TOKEN.lastIndex < text.trimEnd().length) {
    const from = TOKEN.lastIndex
    const m = TOKEN.exec(text)
    if (!m) return refuse(`cannot read "${text.slice(from).trim().slice(0, 24)}"`)
    const [, range, hex, number, unit = '', word, quoted, mark] = m
    if (range) found.push({ kind: 'mark', text: '..' })
    else if (hex) found.push({ kind: 'hex', text: hex })
    else if (number !== undefined) {
      const known = UNITS.find(u => u === unit)
      if (known === undefined) return refuse(`"${unit}" is not a unit. Use one of ${UNITS.filter(Boolean).join(', ')}`)
      found.push({ kind: 'number', value: Number(number), unit: known })
    } else if (word) found.push({ kind: 'word', text: word })
    else if (quoted !== undefined) found.push({ kind: 'text', text: quoted })
    else if (mark) found.push({ kind: 'mark', text: mark })
  }
  return found
}

// -- One value. --

const number = (value: number, unit: Unit = ''): Span => ({ kind: 'number', unit, narrow: value, wide: value })

class Reader {
  private at = 0
  private readonly list: readonly Token[]
  constructor(list: readonly Token[]) { this.list = list }

  peek(): Token | undefined { return this.list[this.at] }
  next(): Token { return this.list[this.at++] ?? refuse('the value ends too early') }
  sees(mark: string): boolean { const t = this.peek(); return t?.kind === 'mark' && t.text === mark }
  takes(mark: string): boolean { if (!this.sees(mark)) return false; this.at++; return true }
  wants(mark: string): void { if (!this.takes(mark)) refuse(`expected "${mark}" here`) }
  get done(): boolean { return this.at >= this.list.length }

  range(): Expression {
    const narrow = this.sum()
    return this.takes('..') ? { kind: 'range', narrow, wide: this.sum() } : narrow
  }

  sum(): Expression {
    let left = this.product()
    for (;;) {
      if (this.takes('+')) left = { kind: 'sum', op: '+', left, right: this.product() }
      else if (this.takes('-')) left = { kind: 'sum', op: '-', left, right: this.product() }
      else return left
    }
  }

  product(): Expression {
    let left = this.single()
    for (;;) {
      if (this.takes('*')) left = { kind: 'sum', op: '*', left, right: this.single() }
      else if (this.takes('/')) left = { kind: 'sum', op: '/', left, right: this.single() }
      else return left
    }
  }

  single(): Expression {
    if (this.takes('(')) { const inner = this.range(); this.wants(')'); return inner }
    if (this.takes('-')) return { kind: 'sum', op: '-', left: { kind: 'value', value: number(0) }, right: this.single() }
    const token = this.next()
    switch (token.kind) {
      case 'number': return { kind: 'value', value: number(token.value, token.unit) }
      case 'hex': {
        const colour = fromHex(token.text)
        return colour ? { kind: 'value', value: { kind: 'colour', colour } } : refuse(`${token.text} is not a colour`)
      }
      case 'text': return this.face(token.text)
      case 'word': return this.sees('(') ? this.call(token.text) : { kind: 'name', name: token.text }
      case 'mark': return refuse(`there is no value before "${token.text}"`)
    }
  }

  // Families are listed from the first choice to the last, the generic one bare.
  private face(first: string): Expression {
    const families = [first]
    while (this.takes(',')) {
      const token = this.next()
      if (token.kind !== 'text' && token.kind !== 'word') return refuse('write a font family in quotes, or a generic one such as serif, sans-serif or monospace')
      families.push(token.text)
    }
    return { kind: 'value', value: { kind: 'face', families } }
  }

  private plain(): number {
    const minus = this.takes('-')
    const token = this.next()
    if (token.kind !== 'number') return refuse('expected a number')
    const value = token.unit === '%' ? token.value / 100 : token.value
    return minus ? -value : value
  }

  private call(name: string): Expression {
    this.wants('(')
    if (name === 'oklch') {
      const [l, c, h] = [this.plain(), this.plain(), this.plain()]
      const a = this.takes('/') ? this.plain() : 1
      this.wants(')')
      if (l < 0 || l > 1) return refuse('the lightness of oklch runs from 0 to 1')
      if (c < 0) return refuse('the chroma of oklch is not below 0')
      return { kind: 'value', value: { kind: 'colour', colour: { l, c, h: ((h % 360) + 360) % 360, a } } }
    }
    if (name === 'curve') {
      const points: number[] = []
      do points.push(this.plain()); while (this.takes(','))
      this.wants(')')
      const [a, b, c, d] = points
      if (points.length !== 4 || a === undefined || b === undefined || c === undefined || d === undefined) return refuse('curve takes four numbers')
      return { kind: 'value', value: { kind: 'curve', points: [a, b, c, d] } }
    }
    if (isCall(name)) {
      const inputs: Expression[] = []
      do inputs.push(this.sum()); while (this.takes(','))
      this.wants(')')
      return inputs.length === CALLS[name] ? { kind: 'call', name, inputs } : refuse(`${name} takes ${CALLS[name]} values`)
    }
    return refuse(`${name}() is not a function here. There are oklch, curve, ${Object.keys(CALLS).join(', ')}`)
  }
}

const whole = (text: string): Expression => {
  const reader = new Reader(tokens(text))
  if (reader.done) return refuse('there is no value')
  const value = reader.range()
  return reader.done ? value : refuse('something is left over after the value')
}

// -- Lines. --

const NAME = /^[a-z][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)*$/
/** The one name that belongs to no facet: the screens that ranges run between. */
const SCREEN = 'screen'
const isFacet = (word: string): word is Facet => FACETS.some(f => f === word)
const isMeasure = (word: string): word is Measure => Object.hasOwn(MEASURES, word)

function splitReason(text: string): [string, string | undefined] {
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
  return { name, facet: name === SCREEN ? undefined : facet, line, value: whole(light), dark: dark === undefined ? undefined : whole(dark.slice('dark:'.length)), because, text }
}

const finer = (...bounds: readonly number[]) => Math.max(...bounds.map(b => (String(b).split('.')[1] ?? '').length)) + 1

const PROMISE = /^([a-z]+)\s*(?:\(([^)]*)\))?\s*(<=|>=|=|in)\s*(.+)$/

function promise(rest: string, line: number): Promise_ {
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
  const [low, high] = parts
  if (!low || parts.length > 2) return refuse('the bound is one number, or two as in "30..42"')
  if (measure === 'area' && parts.some(part => part.unit !== '%')) return refuse('write a share of the picture in %, as in 4%')
  if (relation === 'in') {
    if (!high) return refuse('after "in" come two numbers, as in "30..42"')
    if (high.unit !== low.unit && low.unit !== '') return refuse('the two bounds have different units')
    return { line, measure, of, comparison: '=', low: low.value, high: high.value, digits: finer(low.value, high.value), unit: high.unit, because, text }
  }
  if (high) return refuse('use "in" for two bounds')
  const comparison = COMPARISONS.find(c => c === relation)!
  return {
    line, measure, of, comparison, unit: low.unit, digits: finer(low.value), because, text,
    low: comparison === '<=' ? -Infinity : low.value,
    high: comparison === '>=' ? Infinity : low.value,
  }
}

/** Reads the whole text. Every line that is wrong is told, not the first alone. */
export function readFoundation(source: string): Read<Foundation> {
  const problems: Problem[] = [], definitions: Definition[] = [], promises: Promise_[] = []
  let name: string | undefined, about: string | undefined, facet: Facet | undefined
  source.split(/\r?\n/).forEach((raw, index) => {
    const line = index + 1, text = raw.trim()
    if (!text || text.startsWith('//')) return
    try {
      const head = /^foundation\s+(\S+)(?:\s+"([^"]*)")?$/.exec(text)
      if (head) {
        if (name !== undefined) refuse('the foundation is already named')
        if (!NAME.test(head[1]!)) refuse(`"${head[1]}" is not a name for a foundation`)
        name = head[1]; about = head[2]
        return
      }
      if (isFacet(text)) { facet = text; return }
      if (/^keep\s/.test(text)) { promises.push(promise(text.slice('keep'.length).trim(), line)); return }
      const at = text.indexOf('=')
      if (at < 0) refuse('expected "name = value" or "keep promise"')
      const made = definition(text.slice(0, at).trim(), text.slice(at + 1), line, facet)
      const earlier = definitions.find(d => d.name === made.name)
      if (earlier) refuse(`${made.name} is already decided on line ${earlier.line}`)
      definitions.push(made)
    } catch (problem) {
      if (!(problem instanceof Refusal)) throw problem
      problems.push({ line, why: problem.message })
    }
  })
  if (name === undefined) problems.unshift({ line: 1, why: 'begin with "foundation name"' })
  return problems.length || name === undefined ? { ok: false, problems } : { ok: true, value: { name, about, definitions, promises } }
}

// -- What a name needs. --

function namesIn(expression: Expression | undefined): string[] {
  if (!expression) return []
  switch (expression.kind) {
    case 'value': return []
    case 'name': return [expression.name]
    case 'sum': return [...namesIn(expression.left), ...namesIn(expression.right)]
    case 'range': return [...namesIn(expression.narrow), ...namesIn(expression.wide)]
    case 'call': return expression.inputs.flatMap(namesIn)
  }
}

export interface Need { readonly name: string; readonly needs: readonly string[] }

/** Every name with the names its value is made of, in the order written. */
export const needs = ({ definitions }: Foundation): Need[] =>
  definitions.map(d => ({ name: d.name, needs: [...new Set([...namesIn(d.value), ...namesIn(d.dark)])] }))

export type Order =
  | { readonly kind: 'ordered'; readonly names: readonly string[] }
  | { readonly kind: 'missing'; readonly name: string; readonly wanted: string }
  | { readonly kind: 'circle'; readonly names: readonly string[] }

// -- Values. --

export interface Settled { readonly light: Value; readonly dark: Value | undefined }
export type Values = ReadonlyMap<string, Settled>

function combine(op: '+' | '-' | '*' | '/', a: Value, b: Value): Value {
  if (a.kind !== 'number' || b.kind !== 'number') return refuse('only numbers can be calculated with')
  const each = (f: (x: number, y: number) => number, unit: Unit): Span =>
    ({ kind: 'number', unit, narrow: f(a.narrow, b.narrow), wide: f(a.wide, b.wide) })
  switch (op) {
    case '+': case '-': {
      // Zero has every unit; it is also what a minus sign starts from.
      const zero = (s: Span) => s.unit === '' && s.narrow === 0 && s.wide === 0
      if (a.unit !== b.unit && !zero(a) && !zero(b)) return refuse(`cannot add or subtract ${a.unit || 'a plain number'} and ${b.unit || 'a plain number'}`)
      return each(op === '+' ? (x, y) => x + y : (x, y) => x - y, zero(a) ? b.unit : a.unit)
    }
    case '*':
      if (a.unit !== '' && b.unit !== '') return refuse('only one side of a product has a unit')
      return each((x, y) => x * y, a.unit || b.unit)
    case '/':
      if (b.narrow === 0 || b.wide === 0) return refuse('cannot divide by 0')
      if (b.unit !== '' && b.unit !== a.unit) return refuse('cannot divide by a value of another unit')
      return each((x, y) => x / y, b.unit === '' ? a.unit : '')
  }
}

const asShare = (value: Value): number => {
  if (value.kind !== 'number' || value.narrow !== value.wide) return refuse('a share is one number')
  return value.unit === '%' ? value.narrow / 100 : value.unit === '' ? value.narrow : refuse('a share is a plain number or a percentage')
}
const MOST_CONTRAST = 21
const asRatio = (value: Value): number => {
  if (value.kind !== 'number' || value.unit !== '' || value.narrow !== value.wide) return refuse('a contrast is one plain number, such as 4.5')
  return value.narrow >= 1 && value.narrow <= MOST_CONTRAST ? value.narrow : refuse(`a contrast runs from 1 to ${MOST_CONTRAST}`)
}
const asColour = (value: Value): Colour => (value.kind === 'colour' ? value.colour : refuse('expected a colour here'))
const asLength = (value: Value): Span => (value.kind === 'number' && (value.unit === 'px' || (value.narrow === 0 && value.wide === 0)) ? { ...value, unit: 'px' } : refuse('expected a length in px here'))

function compute(expression: Expression, look: (name: string) => Value): Value {
  switch (expression.kind) {
    case 'value': return expression.value
    case 'name': return look(expression.name)
    case 'sum': return combine(expression.op, compute(expression.left, look), compute(expression.right, look))
    case 'range': {
      const narrow = compute(expression.narrow, look), wide = compute(expression.wide, look)
      if (narrow.kind !== 'number' || wide.kind !== 'number') return refuse('both sides of ".." are numbers')
      if (narrow.unit !== wide.unit) return refuse('the two sides of ".." have different units')
      return { kind: 'number', unit: narrow.unit, narrow: narrow.narrow, wide: wide.wide }
    }
    case 'call': {
      const [first, second, third, fourth] = expression.inputs.map(input => compute(input, look))
      switch (expression.name) {
        case 'mix': return { kind: 'colour', colour: mix(asColour(first!), asColour(second!), asShare(third!)) }
        case 'alpha': return { kind: 'colour', colour: { ...asColour(first!), a: asShare(second!) } }
        case 'over': {
          const ground = asColour(first!), one = asColour(second!), other = asColour(third!)
          return { kind: 'colour', colour: contrast(other, ground) > contrast(one, ground) ? other : one }
        }
        case 'clear': return { kind: 'colour', colour: clear(asColour(first!), asColour(second!), asRatio(third!)) }
        case 'shadow': return { kind: 'shadow', x: asLength(first!), y: asLength(second!), blur: asLength(third!), colour: asColour(fourth!) }
      }
    }
  }
}

/** Computes every value in this order, which names each one after what it needs. */
export function settle(foundation: Foundation, names: readonly string[]): Read<Values> {
  const values = new Map<string, Settled>(), problems: Problem[] = []
  const written = new Map(foundation.definitions.map(d => [d.name, d]))
  for (const name of names) {
    const d = written.get(name)
    if (!d) continue
    const from = (scheme: 'light' | 'dark') => (wanted: string): Value => {
      const settled = values.get(wanted)
      return settled ? (scheme === 'dark' ? settled.dark : undefined) ?? settled.light : refuse(`needs ${wanted}, which has no value`)
    }
    try {
      const light = compute(d.value, from('light'))
      // A value made of names that change in the dark changes with them.
      const follows = namesIn(d.value).some(n => values.get(n)?.dark)
      const dark = d.dark ? compute(d.dark, from('dark')) : follows ? compute(d.value, from('dark')) : undefined
      if (dark && dark.kind !== light.kind) refuse('the light and the dark value are of different kinds')
      values.set(name, { light, dark })
    } catch (problem) {
      if (!(problem instanceof Refusal)) throw problem
      problems.push({ line: d.line, why: `${name}: ${problem.message}` })
    }
  }
  const screen = values.get(SCREEN)?.light
  if (screen && (screen.kind !== 'number' || screen.unit !== 'px' || screen.narrow >= screen.wide)) {
    problems.push({ line: written.get(SCREEN)!.line, why: 'screen runs from the narrowest screen to the widest, as in "390px..1440px"' })
  }
  for (const p of foundation.promises) {
    for (const wanted of p.of) {
      const value = values.get(wanted)
      if (!value) problems.push({ line: p.line, why: `no line decides ${wanted}, which this promise names` })
      else if (value.light.kind !== 'colour') problems.push({ line: p.line, why: `${wanted} is not a colour` })
    }
  }
  return problems.length ? { ok: false, problems } : { ok: true, value: values }
}

/** The screens a range of values runs between when a foundation names none. */
export const USUAL_SCREEN: Span = { kind: 'number', unit: 'px', narrow: 390, wide: 1440 }

export function screenOf(values: Values): Span {
  const named = values.get(SCREEN)?.light
  return named?.kind === 'number' ? named : USUAL_SCREEN
}
