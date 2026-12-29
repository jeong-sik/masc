// Reads from the drawings what the promises of a foundation speak of. Whether
// they are kept is not decided here: the add-on compares these numbers with
// the bounds, and `verdict` does the same where there is no add-on.
import { contrast, toRgb } from './colour.ts'
import { quoted } from './difference/say.ts'
import { measured, shorterSide, smallestIn } from './eyes/counts.ts'
import type { Seen } from './eyes/look.ts'
import type { Line, Pressed } from './eyes/page.ts'
import { area } from './eyes/palette.ts'
import { few } from './few.ts'
import { boundOf, type Measure, type Keep, sortOf } from './foundation.ts'
import { nameOf } from './frames.ts'
import type { Bound, Reading } from './protocol.ts'
import { onItsSide, type Share, toNumber } from './share.ts'
import type { Settled, Values } from './values.ts'

/** How fine each measure is. The others are counted. */
const FINE: Partial<Record<Measure, number>> = { contrast: 1e6, smallest: 100, touch: 100, lead: 100, radius: 100, screens: 1e6 }

/** What a promise reads of a drawing. */
interface Drawn extends Pick<Seen, 'frame' | 'tally' | 'counts'> {
  readonly facts: { readonly lines: readonly Pick<Line, 'by' | 'block' | 'text' | 'chars' | 'size'>[]; readonly pressed: readonly Pick<Pressed, 'at' | 'w' | 'h'>[] }
}

const colourOf = (settled: Settled | undefined, dark: boolean) => {
  const value = (dark ? settled?.dark : undefined) ?? settled?.light
  return value?.kind === 'colour' ? value.colour : undefined
}

function read({ measure, of, low, high }: Keep, values: Values, seen: Drawn): Share | undefined {
  const [first, second] = of.map(name => colourOf(values.get(name), seen.frame.dark))
  if (measure === 'area') return first && area(seen.tally, toRgb(first))
  const value = measure === 'contrast' ? (first && second ? contrast(first, second) : null) : measured(seen.counts, measure)
  return value === null ? undefined : onItsSide(value, FINE[measure] ?? 1, low, high)
}

const past = (value: number, low: number, high: number) => Math.max(low - value, value - high)
/** Two digits, cut so that a number outside its bound never reads as the bound. */
const told = (value: number, low: number, high: number) => String((value < low ? Math.floor(value * 100) : value > high ? Math.ceil(value * 100) : Math.round(value * 100)) / 100)

const MOST_SAID = 24
/** What is written in letters smaller than was promised, or else in the smallest. It can be what the page is about. The texts of an svg share one address. */
function written({ facts }: Drawn, low: number): string {
  const tooSmall = facts.lines.filter(l => l.chars > 1 && l.size < low).sort((a, b) => a.size - b.size), lines = tooSmall.length ? tooSmall : smallestIn(facts.lines)
  return few([...Map.groupBy(lines, l => l.by)].map(([by, here]) => {
    const { text, size } = here[0]!, texts = new Set(here.map(l => l.block)).size
    return `${quoted(text, MOST_SAID)} at ${by}${texts > 1 ? ` (one of ${texts})` : ''}${size > lines[0]!.size ? ` in ${told(size, low, Infinity)}px` : ''}`
  }))
}

/** What is smaller for a finger than was promised, or else the smallest. What stands in a part has one address, however often the part is used. */
function pressed({ facts }: Drawn, low: number): string {
  const all = facts.pressed.toSorted((a, b) => shorterSide(a) - shorterSide(b)), tooSmall = all.filter(p => shorterSide(p) < low)
  return few([...Map.groupBy(tooSmall.length ? tooSmall : all.slice(0, 1), p => p.at)].map(([at, [one]]) => `${at} (${one!.w}x${one!.h}px)`))
}

/** Where that is, for a measure that is taken at one place. */
const WHERE: Partial<Record<Measure, (one: Drawn, low: number) => string>> = { smallest: written, touch: pressed }

export const hold = (promises: readonly Keep[], values: Values, seen: readonly Drawn[]): Bound[] => promises.map(promise => {
  const { measure, low, high, unit, text } = promise, scale = measure === 'area' ? 100 : 1
  const readings = seen.flatMap(one => {
    const value = read(promise, values, one), number = value && toNumber([value[0] * scale, value[1]]), where = WHERE[measure]
    return value && number !== undefined ? [{ number, reading: { value, say: `${told(number, low, high)}${unit} at ${nameOf(one.frame)}${where ? `: ${where(one, low)}` : ''}` } satisfies Reading }] : []
  })
  return {
    text, sort: sortOf(promise), ...(Number.isFinite(low) ? { low: boundOf(measure, low) } : {}), ...(Number.isFinite(high) ? { high: boundOf(measure, high) } : {}),
    readings: readings.sort((a, b) => past(b.number, low, high) - past(a.number, low, high)).map(r => r.reading),
  }
})
