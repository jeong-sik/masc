// What a computed style says, as lists and as lengths. A browser has made px of
// most lengths. It leaves what is a share of a box, and whatever stands in a
// gradient, as it was written.
import { parted, type Term, termsOf } from '../../syntax.ts'

/** The parts of a list, such as the pictures of a ground. */
export const listed = (value: string): readonly string[] => parted(termsOf(value), ',').flatMap(part => { const [first] = part, last = part.at(-1); return first && last ? [value.slice(first.from, last.to)] : [] })

/** What one of each unit comes to, in px of the page. A factor in a formula has none. */
export type Units = Readonly<Record<string, number>>
/** The units of what is left of most lengths: px that something can be enlarged by, and shares of a whole. */
export const unitsIn = (whole: number, zoom: number): Units => ({ '': 1, px: zoom, '%': whole / 100 })

/** Not a number for whatever cannot be read. */
function reckoned(term: Term | undefined, units: Units): number {
  if (term?.kind === 'number') return term.value * (units[term.unit] ?? NaN)
  if (term?.kind === 'block') return sumOf(term.inside, units)
  if (term?.kind !== 'call') return NaN
  const all = parted(term.inside, ',').map(part => sumOf(part, units)), [first = NaN, second = NaN, third = NaN] = all
  switch (term.name) {
    case 'calc': return first
    case 'min': return Math.min(...all)
    case 'max': return Math.max(...all)
    case 'clamp': return Math.max(first, Math.min(second, third))
    default: return NaN
  }
}
/** Sums and products, with a mark between each two: https://www.w3.org/TR/css-values-4/#calc-syntax. */
function sumOf([first, ...rest]: readonly Term[], units: Units): number {
  let sum = 0, now = reckoned(first, units)
  for (let i = 0; i < rest.length; i += 2) {
    const mark = rest[i], by = mark?.kind === 'mark' ? mark.text : '', n = reckoned(rest[i + 1], units)
    if (by === '*') now *= n
    else if (by === '/') now /= n
    else { sum += now; now = by === '+' ? n : by === '-' ? -n : NaN }
  }
  return sum + now
}
/** There is none for a unit or a formula that is not among those above. */
export function lengthOf(term: Term | undefined, units: Units): number | undefined { const n = reckoned(term, units); return Number.isNaN(n) ? undefined : n }
