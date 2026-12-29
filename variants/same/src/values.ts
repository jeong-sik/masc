// Computes what the names of a foundation come to, in an order that names each
// one after what it needs.
import { type Colour, clear, contrast, mix } from './colour.ts'
import { type Expression, hasRange, namesIn, Refusal, refuse, type Span, type Unit, type Value } from './expression.ts'
import { type Facet, type Foundation, type Keep, needsOf, type Problem, type Read, SCREEN } from './foundation.ts'

export interface Settled {
  readonly light: Value
  readonly dark: Value | undefined
  /** The heading that it stands under. */
  readonly facet: Facet | undefined
  /** The names that it is made of. */
  readonly needs: readonly string[]
  /** As somebody wrote it. */
  readonly text: string
}
export type Values = ReadonlyMap<string, Settled>

function combine(op: '+' | '-' | '*' | '/', a: Value, b: Value): Value {
  if (a.kind !== 'number' || b.kind !== 'number') return refuse('only numbers can be calculated with')
  const each = (f: (x: number, y: number) => number, unit: Unit): Span => {
    const narrow = f(a.narrow, b.narrow), wide = f(a.wide, b.wide)
    return Number.isFinite(narrow) && Number.isFinite(wide) ? { kind: 'number', unit, narrow, wide } : refuse('this comes to a number that is too large')
  }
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
  const share = value.unit === '%' ? value.narrow / 100 : value.unit === '' ? value.narrow : refuse('a share is a plain number or a percentage')
  return share >= 0 && share <= 1 ? share : refuse('a share runs from 0% to 100%')
}
const MOST_CONTRAST = 21
const asRatio = (value: Value): number => {
  if (value.kind !== 'number' || value.unit !== '' || value.narrow !== value.wide) return refuse('a contrast is one plain number, such as 4.5')
  return value.narrow >= 1 && value.narrow <= MOST_CONTRAST ? value.narrow : refuse(`a contrast runs from 1 to ${MOST_CONTRAST}`)
}
const asColour = (value: Value): Colour => (value.kind === 'colour' ? value.colour : refuse('expected a colour here'))
const SOLID = 'a solid colour, such as mix(paper, ink, 8%)'
const asGround = (value: Value): Colour => { const colour = asColour(value); return colour.a < 1 ? refuse(`this ground lets through what is below it, so what reads on it cannot be told. Give ${SOLID}`) : colour }
const asLength = (value: Value): Span => (value.kind === 'number' && (value.unit === 'px' || (value.narrow === 0 && value.wide === 0)) ? { ...value, unit: 'px' } : refuse('expected a length in px here'))

/** What an expression comes to, with these values for its names. */
export function compute(expression: Expression, look: (name: string) => Value): Value {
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
          const ground = asGround(first!), one = asColour(second!), other = asColour(third!)
          return { kind: 'colour', colour: contrast(other, ground) > contrast(one, ground) ? other : one }
        }
        case 'clear': return { kind: 'colour', colour: clear(asColour(first!), asGround(second!), asRatio(third!)) }
        case 'shadow': {
          const blur = asLength(third!)
          if (blur.narrow < 0 || blur.wide < 0) return refuse('the third length of shadow is its blur, which is not below 0')
          return { kind: 'shadow', x: asLength(first!), y: asLength(second!), blur, colour: asColour(fourth!) }
        }
      }
    }
  }
}

/** Whether what is below it shows, on a light screen or on a dark one. */
const sheer = ({ light, dark }: Settled) => [light, dark].some(value => value?.kind === 'colour' && value.colour.a < 1)

/** What is in the way of measuring a promise about these colours. */
const inTheWay = ({ measure, of }: Keep, values: Values): string[] => of.flatMap((wanted, at) => {
  const value = values.get(wanted)
  if (!value) return [`no line decides ${wanted}`]
  if (value.light.kind !== 'colour') return [`${wanted} is not a colour`]
  // The first colour of a contrast stands on the second. What lies below any other is written nowhere.
  if (sheer(value) && measure === 'area') return [`${wanted} lets through what is below it, so the picture shows other colours in its place. Decide ${SOLID}, and name that`]
  return sheer(value) && at > 0 ? [`the second name is the ground, and ${wanted} lets through what is below it. Name the ground there, or decide ${SOLID}, and name that`] : []
})

/** Computes every value in this order, which names each one after what it needs. With them it is known which promises can be measured, and the others are set aside. */
export function settle(foundation: Foundation, names: readonly string[]): Read<{ readonly read: Foundation; readonly values: Values }> {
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
      if ([light, dark].some(value => value?.kind === 'number' && value.unit !== 'px' && value.narrow !== value.wide)) refuse('only a length in px can change with the screen. Write one number, or make a length of it, such as text.size * (2.4..3.6)')
      values.set(name, { light, dark, facet: d.facet, needs: needsOf(d), text: d.text })
    } catch (problem) {
      if (!(problem instanceof Refusal)) throw problem
      problems.push({ line: d.line, why: problem.message })
    }
  }
  const screen = values.get(SCREEN)?.light
  if (screen && (screen.kind !== 'number' || screen.unit !== 'px' || screen.narrow > screen.wide)) {
    problems.push({ line: written.get(SCREEN)!.line, why: 'screen runs from the narrowest screen to the widest, as in "390px..1440px". For one size, such as a poster, write its width, as in "1123px"' })
  } else if (screen?.kind === 'number' && screen.narrow === screen.wide) {
    const why = 'this grows with the screen, and screen has one width. Write one length here, or two widths there, as in "390px..1440px"'
    problems.push(...foundation.definitions.filter(d => d.name !== SCREEN && [d.value, d.dark].some(hasRange)).map(({ line }) => ({ line, why })))
  }
  if (problems.length) return { ok: false, problems }
  const judged = foundation.promises.map(promise => ({ promise, why: inTheWay(promise, values).join('; ') }))
  const others = judged.filter(({ why }) => why).map(({ promise: { line, text, because }, why }) => ({ line, text: `keep ${text}${because ? ` because ${because}` : ''}`, why }))
  return { ok: true, value: { read: { ...foundation, promises: judged.filter(({ why }) => !why).map(({ promise }) => promise), unmeasurable: [...foundation.unmeasurable, ...others] }, values } }
}

/** The screens a range of values runs between when a foundation names none. */
export const USUAL_SCREEN: Span = { kind: 'number', unit: 'px', narrow: 390, wide: 1440 }

/** The screens that a design is made for, from the narrowest to the widest. A poster has one. */
export function madeFor(values: Values): Span {
  const named = values.get(SCREEN)?.light
  return named?.kind === 'number' ? named : USUAL_SCREEN
}
/** Those that a length grows between. Where there is one, no line grows, and what a specimen takes by itself grows as it always does. */
export function screenOf(values: Values): Span {
  const made = madeFor(values)
  return made.narrow < made.wide ? made : USUAL_SCREEN
}
