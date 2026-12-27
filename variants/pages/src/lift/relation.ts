// How a custom property is made of others, in the words of a foundation: it
// can calculate, mix two colours, and let one through. Whether that comes to
// the same is for the caller to see, since CSS mixes in other spaces, too.
import { plain } from '../css.ts'
import { refuse, type Unit } from '../expression.ts'
import { deep, parted, type Term } from '../syntax.ts'
import type { Comes } from './ask.ts'
import { isPaint, refersTo, type Sort } from './decides.ts'
import { share, textOf, valueOf } from './value.ts'

/** A name of a foundation, and what it is for. */
export interface Named { readonly name: string; readonly sort: Sort }
export interface Setting {
  /** The text that the terms stand in. */
  readonly source: string
  readonly comes: Comes
  /** Which side of light-dark() is meant. */
  readonly dark: boolean
  /** What a custom property is in the foundation. */
  named(property: string): Named | undefined
}

/** Whether a value is made of others at all, or has another one for the dark. */
export const isMade = (terms: readonly Term[]): boolean => [...deep(terms)].some(t => refersTo(t) !== undefined || (t.kind === 'call' && t.name === 'light-dark'))

const UNITS: readonly Unit[] = ['', 'px', 'em', '%']
const wordsIn = (terms: readonly Term[]) => terms.flatMap(t => (t.kind === 'word' ? [t.text.toLowerCase()] : []))
const isShare = (t: Term) => t.kind === 'number' && t.unit === '%'
/** The parts of a colour in each space, in their order. */
const CHANNELS: Readonly<Record<string, string>> = { rgb: 'r g b', rgba: 'r g b', hsl: 'h s l', hwb: 'h w b', lab: 'l a b', lch: 'l c h', oklab: 'l a b', oklch: 'l c h' }

export function relation(terms: readonly Term[], setting: Setting): string {
  const no = () => refuse('a foundation has no words for it')
  const { source, comes, dark, named } = setting

  /** color-mix(in oklab, one 30%, other) */
  const mixed = (inside: readonly Term[]): string => {
    const [, one = [], other = []] = parted(inside, ',')
    const said = (part: readonly Term[]) => part.flatMap(t => (t.kind === 'number' && isShare(t) ? [t.value] : []))[0]
    const p = said(one), q = said(other), first = p ?? (q === undefined ? 50 : 100 - q), second = q ?? 100 - first
    const a = one.filter(t => !isShare(t)), b = other.filter(t => !isShare(t)), isClear = (part: readonly Term[]) => wordsIn(part)[0] === 'transparent'
    if (first + second <= 0) return no()
    if (isClear(b)) return `alpha(${whole(a)}, ${share(first / 100)})`
    if (isClear(a)) return `alpha(${whole(b)}, ${share(second / 100)})`
    return `mix(${whole(a)}, ${whole(b)}, ${share(second / (first + second))})`
  }
  /** rgb(from var(--ink) r g b / 30%) */
  const relative = (name: string, [, ...inside]: readonly Term[]): string => {
    const [body = [], after = []] = parted(inside, '/'), [base, ...channels] = body, [strength, more] = after
    if (!base || channels.length !== 3 || wordsIn(channels).join(' ') !== CHANNELS[name] || strength?.kind !== 'number' || more) return no()
    return `alpha(${whole([base])}, ${share(strength.unit === '%' ? strength.value / 100 : strength.value)})`
  }
  /** What stands inside calc(). */
  const sum = (inside: readonly Term[]): string => inside.map(t => (t.kind === 'mark' ? ('+-*/'.includes(t.text) ? t.text : no()) : t.kind === 'block' ? `(${sum(t.inside)})` : t.kind === 'call' && t.name === 'calc' ? `(${sum(t.inside)})` : whole([t]))).join(' ')

  const whole = (all: readonly Term[]): string => {
    const [term, ...more] = all
    if (!term) return no()
    if (more.length) return shadow(all)
    if (term.kind === 'number') return UNITS.some(u => u === term.unit) ? `${plain(term.value)}${term.unit}` : no()
    const property = refersTo(term)
    if (property !== undefined) return named(property)?.name ?? no()
    if (isPaint(term)) { const colour = valueOf('colour', source.slice(term.from, term.to), comes); if (colour) return textOf(colour) }
    if (term.kind !== 'call') return no()
    switch (term.name) {
      case 'calc': return sum(term.inside)
      case 'light-dark': return whole(parted(term.inside, ',')[dark ? 1 : 0] ?? [])
      case 'color-mix': return mixed(term.inside)
      case 'clamp': { const [low = [], , high = []] = parted(term.inside, ','); return `${whole(low)}..${whole(high)}` }
      default: return wordsIn(term.inside)[0] === 'from' ? relative(term.name, term.inside) : no()
    }
  }
  /** Two or three lengths and a colour, which can come first. */
  const shadow = (all: readonly Term[]): string => {
    const isColour = (t: Term) => { const of = refersTo(t); return of === undefined ? t.kind !== 'number' && !(t.kind === 'call' && t.name === 'calc') : named(of)?.sort === 'colour' }, colours = all.filter(isColour), lengths = all.filter(t => !isColour(t))
    const [x, y, blur, spread] = lengths
    if (!x || !y || colours.length !== 1 || (spread && !(spread.kind === 'number' && spread.value === 0))) return no()
    return `shadow(${whole([x])}, ${whole([y])}, ${blur ? whole([blur]) : '0px'}, ${whole(colours)})`
  }
  return whole(terms)
}
