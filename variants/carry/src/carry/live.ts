// A value of a foundation as CSS that still names what it is made of, so that a
// change of --text-size moves the title too. On every screen it comes to what
// the engine drew there. The engine computes both ends of a length and draws a
// straight line between them, and so does this. Where CSS has no words for a
// relation there is no answer, and whoever asked writes the numbers.
import { cssColour, cssName, cssValue, plain } from '../css.ts'
import { type Expression, namesIn, refuse, type Span, type Value } from '../expression.ts'
import { compute } from '../values.ts'

/** The values that names have in the light or in the dark, and the screens that lengths grow between. */
export interface Scene { readonly look: (name: string) => Value; readonly screen: Span }

/**
 * How far this screen is on the way from the narrowest to the widest, from 0 to
 * 1. A name of a foundation cannot begin like this.
 */
export const ALONG = '--_along'
/** The same way as a product with this name goes it. */
export const alongName = (name: string): string => `${ALONG}-${cssName(name).slice('--'.length)}`

/**
 * Not every browser divides a length by a length yet, but all of them give it
 * back from the angle between the two. Firefox 148 takes that angle of px
 * alone, so the width of the screen has to be a property that is known as a
 * length: then it is in px before anything reads it.
 */
export const SCREEN_WIDTH = '--_screen'
export const KNOWN_WIDTH = `@property ${SCREEN_WIDTH} { syntax: "<length>"; inherits: true; initial-value: 0px; }`
export const along = ({ narrow, wide }: Span): string =>
  `tan(atan2(clamp(0px, var(${SCREEN_WIDTH}) - ${plain(narrow)}px, ${plain(wide - narrow)}px), ${plain(wide - narrow)}px))`

/**
 * What grows by itself and is multiplied by a..b would grow in a bend. The way
 * from a to b is weighed by how much the name has grown, which makes it a line.
 */
export const alongWith = ({ narrow, wide }: Span): string =>
  `calc(${plain(wide)} * var(${ALONG}) / (${plain(narrow)} * (1 - var(${ALONG})) + ${plain(wide)} * var(${ALONG})))`

/** How tightly a piece of a calculation holds together, which decides whether it needs brackets. */
const SUM = 0, PRODUCT = 1, WORD = 2
interface Said { readonly css: string; readonly tight: typeof SUM | typeof PRODUCT | typeof WORD }
const word = (css: string): Said => ({ css, tight: WORD })
const held = ({ css, tight }: Said, least: number) => (tight < least ? `(${css})` : css)
const whole = (said: Said | undefined) => said && (said.tight === WORD ? said.css : `calc(${said.css})`)

/** A factor as it was written. It can be small, so what counts are its digits and not its places. */
const DIGITS = 9
const exact = (n: number) => String(Number(n.toPrecision(DIGITS)))

const isStill = ({ narrow, wide }: Span) => narrow === wide
const isNothing = ({ unit, narrow, wide }: Span) => unit === '' && narrow === 0 && wide === 0

/** A length that grows with the screen, by the numbers that a foundation gives: where it starts, and what it gains between the screens. */
function growing({ narrow, wide }: Span, screen: Span): string {
  const gains = wide - narrow, by = `(100vw - ${exact(screen.narrow)}px) * ${exact(Math.abs(gains))} / ${exact(screen.wide - screen.narrow)}`
  const between = narrow === screen.narrow && wide === screen.wide ? '100vw' : `${exact(narrow)}px ${gains < 0 ? '-' : '+'} ${by}`
  return `clamp(${exact(Math.min(narrow, wide))}px, ${between}, ${exact(Math.max(narrow, wide))}px)`
}

/** A value by its numbers alone. */
export function counted(value: Value, screen: Span): string {
  if (value.kind === 'number' && value.unit === 'px' && !isStill(value)) return growing(value, screen)
  if (value.kind === 'shadow') return `${[value.x, value.y, value.blur].map(length => counted(length, screen)).join(' ')} ${cssColour(value.colour)}`
  return cssValue(value, screen)
}

/** The CSS of a value, or undefined where CSS cannot say how it is made. */
export function living(expression: Expression, { look, screen }: Scene): string | undefined {
  const spanOf = (e: Expression): Span => { const value = compute(e, look); return value.kind === 'number' ? value : refuse('expected a number here') }
  const colourOf = (e: Expression) => { const value = compute(e, look); return value.kind === 'colour' ? value.colour : refuse('expected a colour here') }

  /** A name times a..b, for a length that grows. */
  const stretched = (e: Expression, by: Span, factor: Span): Said | undefined => {
    const said = number(e, true), step = factor.wide - factor.narrow
    let way = ALONG
    if (!isStill(by)) {
      if (e.kind !== 'name' || by.narrow <= 0 || by.wide <= 0) return undefined
      way = alongName(e.name)
    }
    return said && { css: `${held(said, PRODUCT)} * (${exact(factor.narrow)} ${step < 0 ? '-' : '+'} ${Math.abs(step) === 1 ? '' : `${exact(Math.abs(step))} * `}var(${way}))`, tight: PRODUCT }
  }

  const sum = ({ op, left, right }: Extract<Expression, { kind: 'sum' }>, grows: boolean): Said | undefined => {
    const a = spanOf(left), b = spanOf(right)
    const moves = (s: Span) => grows && !isStill(s), written = (e: Expression, s: Span) => s.unit === '' && moves(s) && !namesIn(e).length
    if (op === '*' && written(right, b)) return stretched(left, a, b)
    if (op === '*' && written(left, a)) return stretched(right, b, a)
    // Neither the product of two lines nor what a line divides is a line.
    if ((op === '*' && moves(a) && moves(b)) || (op === '/' && (moves(b) || b.unit !== ''))) return undefined
    const one = number(left, grows), other = number(right, grows)
    if (!one || !other) return undefined
    switch (op) {
      // In CSS a bare 0 cannot be added to a length.
      case '+': return isNothing(a) ? other : isNothing(b) ? one : { css: `${one.css} + ${other.css}`, tight: SUM }
      case '-': return isNothing(b) ? one : isNothing(a) ? { css: `-1 * ${held(other, PRODUCT)}`, tight: PRODUCT } : { css: `${one.css} - ${held(other, PRODUCT)}`, tight: SUM }
      case '*': return { css: `${held(one, PRODUCT)} * ${held(other, PRODUCT)}`, tight: PRODUCT }
      case '/': return { css: `${held(one, PRODUCT)} / ${held(other, WORD)}`, tight: PRODUCT }
    }
  }

  /** Lengths in px grow with the screen. Every other number is drawn as it is on the widest one. */
  const number = (e: Expression, grows: boolean): Said | undefined => {
    const span = spanOf(e)
    if (!namesIn(e).length) return isStill(span) || !grows ? word(`${exact(span.wide)}${span.unit}`) : span.unit === 'px' ? word(growing(span, screen)) : undefined
    switch (e.kind) {
      case 'name': return isStill(span) || grows === (span.unit === 'px') ? word(`var(${cssName(e.name)})`) : undefined
      case 'sum': return sum(e, grows)
      case 'value': case 'range': case 'call': return undefined
    }
  }

  const percent = (e: Expression): { readonly css: string | undefined; readonly share: number } => {
    const { unit, narrow } = spanOf(e), share = unit === '%' ? narrow / 100 : narrow
    if (!namesIn(e).length) return { css: `${plain(share * 100)}%`, share }
    const said = number(e, false)
    return { css: said && (unit === '%' ? whole(said) : `calc(${held(said, PRODUCT)} * 100%)`), share }
  }

  const colour = (e: Expression): string | undefined => {
    if (!namesIn(e).length) return cssColour(colourOf(e))
    if (e.kind === 'name') return `var(${cssName(e.name)})`
    if (e.kind !== 'call') return undefined
    const [first, second, third] = e.inputs
    if (!first || !second) return undefined
    switch (e.name) {
      case 'mix': {
        if (!third) return undefined
        const one = colour(first), other = colour(second), { css, share } = percent(third)
        // CSS weighs each colour by its alpha before it mixes. The engine does not, and with one alpha both come to the same.
        return one && other && css && share >= 0 && share <= 1 && colourOf(first).a === colourOf(second).a ? `color-mix(in oklab, ${one}, ${other} ${css})` : undefined
      }
      case 'alpha': {
        const one = colour(first), { css, share } = percent(second)
        // Mixed with nothing, a colour keeps its share of its own alpha, so it has to have all of it.
        return one && css && share >= 0 && share <= 1 && colourOf(first).a === 1 ? `color-mix(in oklab, ${one} ${css}, transparent)` : undefined
      }
      // These two ask how well a colour reads on another, which CSS cannot measure.
      case 'over': case 'clear': case 'shadow': return undefined
    }
  }

  const shadow = (e: Expression): string | undefined => {
    if (e.kind !== 'call') return undefined
    const [x, y, blur, ink] = e.inputs, parts = [...[x, y, blur].map(part => part && whole(number(part, true))), ink && colour(ink)]
    return parts.every(part => part !== undefined) ? parts.join(' ') : undefined
  }

  const value = compute(expression, look)
  if (!namesIn(expression).length) return counted(value, screen)
  if (expression.kind === 'name') return `var(${cssName(expression.name)})`
  switch (value.kind) {
    case 'number': return whole(number(expression, value.unit === 'px'))
    case 'colour': return colour(expression)
    case 'shadow': return shadow(expression)
    case 'face': case 'curve': return undefined
  }
}
