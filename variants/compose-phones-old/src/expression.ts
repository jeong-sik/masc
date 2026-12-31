// The value that one line gives a name: a number, a colour, a face, or what
// comes of other names. Text becomes an expression here; `values` computes it.
import { type Colour, fromHex } from './colour.ts'

export type Unit = 'px' | 'em' | 'ms' | '%' | 'deg' | ''
const UNITS: readonly Unit[] = ['px', 'em', 'ms', '%', 'deg', '']

/** From the narrowest screen to the widest. Most values have one number twice. */
export interface Span { readonly kind: 'number'; readonly unit: Unit; readonly narrow: number; readonly wide: number }
export interface Paint { readonly kind: 'colour'; readonly colour: Colour }
/** `own` leaves its fonts as large as they are by themselves, as a product that is there already shows them. All others are levelled. */
export interface Face { readonly kind: 'face'; readonly families: readonly string[]; readonly own: boolean }
export interface Curve { readonly kind: 'curve'; readonly points: readonly [number, number, number, number] }
export interface Shadow { readonly kind: 'shadow'; readonly x: Span; readonly y: Span; readonly blur: Span; readonly colour: Colour }
export type Value = Span | Paint | Face | Curve | Shadow

export type Expression =
  | { readonly kind: 'value'; readonly value: Value }
  | { readonly kind: 'name'; readonly name: string }
  | { readonly kind: 'sum'; readonly op: '+' | '-' | '*' | '/'; readonly left: Expression; readonly right: Expression }
  | { readonly kind: 'range'; readonly narrow: Expression; readonly wide: Expression }
  | { readonly kind: 'call'; readonly name: keyof typeof CALLS; readonly inputs: readonly Expression[] }

/** The words of CSS for a kind of font. One of them stands for whatever font a machine has of it. */
export const GENERIC: ReadonlySet<string> = new Set(['serif', 'sans-serif', 'monospace', 'cursive', 'fantasy', 'system-ui', 'ui-serif', 'ui-sans-serif', 'ui-monospace', 'ui-rounded', 'math', 'emoji', 'fangsong'])

/** The functions whose inputs can be other names, and how many each takes. */
const CALLS = { mix: 3, alpha: 2, over: 3, clear: 3, shadow: 4 } as const
const isCall = (name: string): name is keyof typeof CALLS => Object.hasOwn(CALLS, name)

/** What is wrong with a text, for the one who wrote it. */
export class Refusal extends Error {}
export const refuse = (why: string): never => { throw new Refusal(why) }

// -- Words of one line. --

type Token =
  | { readonly kind: 'number'; readonly value: number; readonly unit: Unit }
  | { readonly kind: 'word'; readonly text: string }
  | { readonly kind: 'text'; readonly text: string }
  /** Words that cannot be the name of a line, such as `Noto Sans KR`. */
  | { readonly kind: 'bare'; readonly text: string }
  | { readonly kind: 'hex'; readonly text: string }
  | { readonly kind: 'mark'; readonly text: string }

// As in CSS, all that is beyond ASCII is a letter.
const TOKEN = /\s*(?:(\.\.)|(#[0-9a-zA-Z]+)|(\d+(?:\.\d+)?|\.\d+)([a-zA-Z%]*)|([a-z][a-z0-9-]*(?:\.[a-z0-9][a-z0-9-]*)*)(?![\w\u0080-\uffff])|"([^"]*)"|'([^'"]*)'|([a-zA-Z_\u0080-\uffff][\w\u0080-\uffff-]*(?:\s+[\w\u0080-\uffff][\w\u0080-\uffff-]*)*)|([-+*/(),|:]))/y
/** So much of a text is said again, for its writer to find the place. */
const SAID = 24

export function tokens(text: string): Token[] {
  const found: Token[] = []
  TOKEN.lastIndex = 0
  while (TOKEN.lastIndex < text.trimEnd().length) {
    const from = TOKEN.lastIndex
    const m = TOKEN.exec(text)
    if (!m) return refuse(`cannot read "${text.slice(from).trim().slice(0, SAID)}"`)
    const [, range, hex, number, unit = '', word, double, quoted = double, bare, mark] = m
    if (range) found.push({ kind: 'mark', text: '..' })
    else if (hex) found.push({ kind: 'hex', text: hex })
    else if (number !== undefined) {
      const known = UNITS.find(u => u === unit), value = Number(number)
      if (known === undefined) return refuse(`"${unit}" is not a unit. Use one of ${UNITS.filter(Boolean).join(', ')}`)
      if (!Number.isFinite(value)) return refuse('a number is too large to calculate with')
      found.push({ kind: 'number', value, unit: known })
    } else if (word) found.push({ kind: 'word', text: word })
    else if (quoted !== undefined) found.push({ kind: 'text', text: quoted })
    else if (bare) found.push({ kind: 'bare', text: bare })
    else if (mark) found.push({ kind: 'mark', text: mark })
  }
  return found
}

// -- One value. --

const number = (value: number, unit: Unit = ''): Span => ({ kind: 'number', unit, narrow: value, wide: value })
/** CSS takes `Serif` for the kind of font, too. */
const familyOf = (words: string): string => (GENERIC.has(words.toLowerCase()) ? words.toLowerCase() : words)

class Reader {
  private at = 0
  private readonly list: readonly Token[]
  /** Whether a font can stand here without quotes. */
  private readonly isType: boolean
  constructor(list: readonly Token[], isType: boolean) { this.list = list; this.isType = isType }

  peek(): Token | undefined { return this.list[this.at] }
  next(): Token { return this.list[this.at++] ?? refuse('the value ends too early') }
  sees(mark: string): boolean { const t = this.peek(); return t?.kind === 'mark' && t.text === mark }
  takes(mark: string): boolean { if (!this.sees(mark)) return false; this.at++; return true }
  wants(mark: string): void { if (!this.takes(mark)) refuse(`expected "${mark}" here`) }
  get done(): boolean { return this.at >= this.list.length }

  /** One word in small letters is the name of a line. With a comma after it, it is a font, since nothing else is listed. */
  whole(): Expression {
    const after = this.list.slice(this.sees('-') ? 1 : 0).find(t => t.kind !== 'word' && t.kind !== 'bare')
    return this.isType && after?.kind === 'mark' && after.text === ',' ? this.face(this.font()) : this.range()
  }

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
      case 'bare': return this.isType ? this.face(familyOf(token.text)) : refuse(`"${token.text.slice(0, SAID)}" is no value and no name of a line. A name has small letters, and a font stands in quotes or under "type"`)
      case 'word': return this.sees('(') ? this.call(token.text) : { kind: 'name', name: token.text }
      case 'mark': return refuse(`there is no value before "${token.text}"`)
    }
  }

  // Families are listed from the first choice to the last.
  private face(first: string, own = false): Expression {
    const families = [first]
    while (this.takes(',')) families.push(this.font())
    // These would end the name, or the whole style, where it is written into the page.
    if (families.some(family => /[\\<\u0000-\u001f\u007f]/.test(family))) return refuse('the name of a font family has no backslash, no "<" and no control character in it')
    return { kind: 'value', value: { kind: 'face', families, own } }
  }

  /** A family as a list of CSS has it: in quotes, or as words, which can begin as `-apple-system` does. */
  private font(): string {
    const first = this.peek(), words: string[] = []
    if (first?.kind === 'text') { this.at++; return first.text }
    const hyphen = this.takes('-') ? '-' : ''
    for (let word = this.peek(); word?.kind === 'word' || word?.kind === 'bare'; word = this.peek()) { this.at++; words.push(word.text) }
    const line = words.find(word => word.includes('.'))
    if (line) return refuse(`${line} is the name of a line, and stands alone. A list has the names of fonts`)
    return words.length ? familyOf(hyphen + words.join(' ')) : refuse('a list has the names of fonts, with commas between them. Where one cannot be read, write it in quotes')
  }

  /** A number, with what one of it comes to in each unit that it can have. */
  private plain(units: Partial<Record<Unit, number>> = { '': 1 }): number {
    const minus = this.takes('-')
    const token = this.next()
    if (token.kind !== 'number') return refuse('expected a number')
    const one = units[token.unit] ?? refuse(`${token.value}${token.unit} does not fit here. A plain number does`)
    return minus ? -token.value * one : token.value * one
  }

  private call(name: string): Expression {
    this.wants('(')
    if (name === 'oklch') {
      // The units are those of CSS, where all of the chroma is 0.4.
      const l = this.plain({ '': 1, '%': 0.01 }), c = this.plain({ '': 1, '%': 0.004 }), h = this.plain({ '': 1, deg: 1 })
      const a = this.takes('/') ? this.plain({ '': 1, '%': 0.01 }) : 1
      this.wants(')')
      if (l < 0 || l > 1) return refuse('the lightness of oklch runs from 0 to 1')
      if (c < 0) return refuse('the chroma of oklch is not below 0')
      if (a < 0 || a > 1) return refuse('what stands after "/" in oklch runs from 0, where nothing is seen, to 1')
      return { kind: 'value', value: { kind: 'colour', colour: { l, c, h: ((h % 360) + 360) % 360, a } } }
    }
    if (name === 'curve') {
      const points: number[] = []
      do points.push(this.plain()); while (this.takes(','))
      this.wants(')')
      const [a, b, c, d] = points
      if (points.length !== 4 || a === undefined || b === undefined || c === undefined || d === undefined) return refuse('curve takes four numbers')
      if ([a, c].some(time => time < 0 || time > 1)) return refuse('the first and the third number of curve are times, and run from 0 to 1')
      return { kind: 'value', value: { kind: 'curve', points: [a, b, c, d] } }
    }
    if (name === 'own') {
      const face = this.face(this.font(), true)
      this.wants(')')
      return face
    }
    if (isCall(name)) {
      const inputs: Expression[] = []
      do inputs.push(this.sum()); while (this.takes(','))
      this.wants(')')
      return inputs.length === CALLS[name] ? { kind: 'call', name, inputs } : refuse(`${name} takes ${CALLS[name]} values`)
    }
    return refuse(`${name}() is not a function here. There are oklch, curve, own, ${Object.keys(CALLS).join(', ')}`)
  }
}

// Every bracket and every minus is read by a call within a call, and thousands of those have no room.
const MOST_TOKENS = 1000

/** Reads one whole value. Under `type` a font needs no quotes. */
export const readValue = (text: string, isType = false): Expression => {
  const words = tokens(text), reader = new Reader(words, isType)
  if (words.length > MOST_TOKENS) return refuse(`a value is made of ${MOST_TOKENS} numbers, words and marks at most`)
  if (reader.done) return refuse('there is no value')
  const value = reader.whole()
  return reader.done ? value : refuse('something is left over after the value')
}

/** Whether it says two values where others say one, as in 16px..18px. */
export function hasRange(expression: Expression | undefined): boolean {
  if (!expression) return false
  switch (expression.kind) {
    case 'value': case 'name': return false
    case 'sum': return hasRange(expression.left) || hasRange(expression.right)
    case 'range': return true
    case 'call': return expression.inputs.some(hasRange)
  }
}

/** Whether it is a list of fonts that says so itself, and not by another name, that they keep their own measures. */
export const saysOwn = (made: Expression | undefined): boolean => made?.kind === 'value' && made.value.kind === 'face' && made.value.own

/** The names that a value is made of. */
export function namesIn(expression: Expression | undefined): string[] {
  if (!expression) return []
  switch (expression.kind) {
    case 'value': return []
    case 'name': return [expression.name]
    case 'sum': return [...namesIn(expression.left), ...namesIn(expression.right)]
    case 'range': return [...namesIn(expression.narrow), ...namesIn(expression.wide)]
    case 'call': return expression.inputs.flatMap(namesIn)
  }
}
