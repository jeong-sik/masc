// tokens.json tells a foundation to the tools that read the Design Tokens
// Format Module 2025.10, https://www.designtokens.org/tr/2025.10/format/. A
// token of that format is one value, with no word for how it is made. So a
// length that grows stands there as it is on the widest screen, and what has no
// place stands beside its token under $extensions.
import { type Colour, fitted, toHex } from '../colour.ts'
import { cssName, plain } from '../css.ts'
import { type Expression, namesIn, saysOwn, type Span, type Value } from '../expression.ts'
import { type Definition, FACETS } from '../foundation.ts'
import type { Loss, Outcome } from '../loss.ts'
import { screenOf } from '../values.ts'
import { type Decided, hasDark, madeOf, valueOf, writtenOf } from './decided.ts'

export const TOKENS = 'tokens.json', DARK_TOKENS = 'tokens.dark.json'
const SCHEMA = 'https://www.designtokens.org/schemas/2025.10/format.json'
/** The key of what we write beside a token. */
export const OURS = 'masc.design-studio'

type Json = string | number | boolean | readonly Json[] | { readonly [name: string]: Json }
interface Token { readonly $type?: string; readonly $value: Json }

const TURN = 360
const short = (n: number) => Number(plain(n)), share = (n: number) => short(Math.min(1, Math.max(0, n)))
/** As it is drawn: one that sRGB has no room for gives way to the one that fits. */
function colour(decided: Colour): Json {
  const { l, c, h, a } = fitted(decided)
  return { colorSpace: 'oklch', components: [share(l), short(c), short(h) % TURN], ...(a < 1 ? { alpha: share(a) } : {}), hex: toHex({ l, c, h, a: 1 }) }
}
const length = ({ wide }: Span): Json => ({ value: short(wide), unit: 'px' })

const LIGHTEST = 1, HEAVIEST = 1000
function number(name: string, span: Span): Token {
  const value = short(span.wide), isWeight = /(^|\.)weight$/.test(name) && value >= LIGHTEST && value <= HEAVIEST
  switch (span.unit) {
    case 'px': return { $type: 'dimension', $value: length(span) }
    case 'ms': return { $type: 'duration', $value: { value, unit: 'ms' } }
    case '': return { $type: isWeight ? 'fontWeight' : 'number', $value: value }
    case 'em': case '%': case 'deg': return { $type: 'number', $value: value }
  }
}

const isNumber = (value: Value): value is Span => value.kind === 'number'
const grows = (value: Value): boolean => (value.kind === 'shadow' ? [value.x, value.y, value.blur] : [value]).some(v => isNumber(v) && v.narrow !== v.wide)
const NO_PLACE = new Set(['em', '%', 'deg'])

/** What becomes of a value that the format cannot tell whole. */
function lossOf(made: Expression, value: Value): Pick<Loss, 'outcome' | 'say'> | undefined {
  const tell = (outcome: Outcome, say: string) => ({ outcome, say })
  if (made.kind === 'name') return undefined
  if (grows(value)) return tell('approximated', 'One value, that of the widest screen. How it grows stands beside it under $extensions.')
  if (isNumber(value) && NO_PLACE.has(value.unit)) return tell('approximated', 'A plain number, because the format measures in px and rem alone. Its unit stands beside it under $extensions.')
  return namesIn(made).length ? tell('frozen', 'The value without the relation that makes it, which stands beside it under $extensions.') : undefined
}

export function tokens(decided: Decided): { readonly light: string; readonly dark: string | undefined; readonly lost: readonly Loss[] } {
  const { read, values } = decided, facetOf = new Map(read.definitions.map(d => [d.name, d.facet])), key = (name: string) => cssName(name).slice('--'.length)
  /** A value that one name gives stays a reference to it. */
  const reference = (made: Expression | undefined, fits: (value: Value) => boolean): string | undefined => {
    const facet = made?.kind === 'name' ? facetOf.get(made.name) : undefined
    return made?.kind === 'name' && facet && fits(valueOf(decided, made.name, false)) ? `{${facet}.${key(made.name)}}` : undefined
  }
  const told = (name: string, made: Expression, value: Value): Token => {
    const same = reference(made, () => true)
    if (same) return { $value: same }
    switch (value.kind) {
      case 'number': return number(name, value)
      case 'colour': return { $type: 'color', $value: colour(value.colour) }
      // A name in braces would be read as a reference.
      case 'face': return { $type: 'fontFamily', $value: value.families.map(family => family.replace(/[{}]/g, '')) }
      case 'curve': return { $type: 'cubicBezier', $value: value.points }
      case 'shadow': {
        const [x, y, blur, ink] = made.kind === 'call' ? made.inputs : [], inPx = (v: Value) => isNumber(v) && v.unit === 'px'
        return { $type: 'shadow', $value: {
          color: reference(ink, v => v.kind === 'colour') ?? colour(value.colour),
          offsetX: reference(x, inPx) ?? length(value.x), offsetY: reference(y, inPx) ?? length(value.y), blur: reference(blur, inPx) ?? length(value.blur), spread: { value: 0, unit: 'px' },
        } }
      }
    }
  }
  const token = (d: Definition, dark: boolean): Json => {
    const made = madeOf(d, dark), value = valueOf(decided, d.name, dark), lost = lossOf(made, value)
    const beside = {
      ...(lost && namesIn(made).length ? { made: writtenOf(d, dark) } : {}),
      ...(saysOwn(made) ? { own: true } : {}),
      ...(lost && isNumber(value) && grows(value) ? { narrowest: short(value.narrow), widest: short(value.wide) } : {}),
      ...(lost && isNumber(value) && NO_PLACE.has(value.unit) ? { unit: value.unit } : {}),
      // The file for a light screen can be read back alone.
      ...(!dark && hasDark(decided, d.name) ? { dark: token(d, true) } : {}),
    }
    return { ...told(d.name, made, value), ...(d.because ? { $description: d.because } : {}), ...(Object.keys(beside).length ? { $extensions: { [OURS]: beside } } : {}) }
  }
  const file = (dark: boolean): string => {
    const { narrow, wide } = screenOf(values)
    // A key has no full stop in it. Whoever reads this file back finds the names here.
    const names = read.definitions.map(d => d.name).filter(name => name.includes('.'))
    const promises = read.promises.map(({ text, because }) => `${text}${because ? ` because ${because}` : ''}`)
    const head = { $schema: SCHEMA, $description: `${read.name}${read.about ? `: ${read.about}` : ''}`, $extensions: { [OURS]: { screens: { narrowest: narrow, widest: wide }, names, promises } } }
    const groups = FACETS.flatMap(facet => { const some = read.definitions.filter(d => d.facet === facet); return some.length ? [`  "${facet}": {\n${some.map(d => `    ${JSON.stringify(key(d.name))}: ${JSON.stringify(token(d, dark))}`).join(',\n')}\n  }`] : [] })
    return `{\n${[...Object.entries(head).map(([name, value]) => `  ${JSON.stringify(name)}: ${JSON.stringify(value)}`), ...groups].join(',\n')}\n}\n`
  }

  const night = read.definitions.some(d => hasDark(decided, d.name))
  return { light: file(false), dark: night ? file(true) : undefined, lost: [
    ...read.definitions.flatMap(d => { const lost = d.facet && lossOf(d.value, valueOf(decided, d.name, false)); return lost ? [{ in: TOKENS, what: d.name, ...lost }] : [] }),
    ...(night ? [{ in: TOKENS, what: 'dark', outcome: 'approximated' as const, say: `The format has one value for a token. ${TOKENS} has those for a light screen, and ${DARK_TOKENS} all of them as they are on a dark one.` }] : []),
    ...(read.promises.length ? [{ in: TOKENS, what: 'keep', outcome: 'dropped' as const, say: 'The format has no promises. They stand as words under $extensions, and in foundation.txt and DESIGN.md.' }] : []),
  ] }
}
