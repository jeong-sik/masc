// How tall the layers of a sheet are, so that a colour takes the share of the
// picture that is promised for it, on every screen and however long its words
// come out.
import type { Paint } from './facts.ts'

/** A layer, in px. */
export interface Track {
  /** How tall its words are, by a guess. */
  readonly need?: number
  /** How much of it is seen at the least. */
  readonly least?: number
  /** The part of the sheet that its colour takes. */
  readonly part?: number
  /** The most of the width that the colour takes, where its words stand beside it. */
  readonly widest?: number
}

/** What is promised is a bound, and pixels are rounded. */
const SAFE = 0.95
/** A promise of up to half the sheet would only make the sheet longer. */
const MOST = 0.3
/** The part of the sheet that is painted with a colour, where one is promised. */
export const partOf = ({ share, isLeast }: Paint): number | undefined => (share === undefined ? undefined : isLeast ? share / SAFE : Math.min(MOST, share * SAFE))

/** Words on a colour that takes less than this would take more than their share of the sheet, or make all of it taller. */
const SMALL = 0.15
export const isSmall = (paint: Paint): boolean => (partOf(paint) ?? 1) < SMALL

/** How tall each of so many layers is that have no promise, so that together they are about as tall as a screen. */
const SCREEN = 720
export const evenly = (count: number, thin: number, thick: number): number => Math.min(thick, Math.max(thin, SCREEN / Math.max(1, count)))

const total = (some: readonly number[]) => some.reduce((a, b) => a + b, 0)
/** How much of the height a colour takes, so that it takes its part of the sheet. */
const heightOf = ({ part = 0, widest = 1 }: Track) => (part ? part / widest : 0)
/** All of them together leave at least so much to the rest. */
const LEFT = 0.15

export interface Rows {
  readonly css: string
  /** How much of the width the colour of each layer takes. */
  readonly across: readonly number[]
}
/** The rows of a grid. A layer without a promise is as tall as its words come out, and one with a promise has its share of them all. */
export function rowsOf(tracks: readonly Track[]): Rows {
  const scale = Math.min(1, (1 - LEFT) / (total(tracks.map(heightOf)) || 1))
  const layers = tracks.map(track => { const { need = 0, least = 0, widest = 1 } = track; return { need: Math.max(need, least), least, widest, share: heightOf(track) * scale } })
  const words = total(layers.map(l => (l.share ? 0 : l.need))), left = 1 - total(layers.map(l => l.share))
  // Words on a colour have to fit into its share. What the others do not fill for that goes to the first one, the ground.
  const asked = Math.max(0, ...layers.map(l => (l.share && l.widest === 1 ? l.need / l.share : 0))), spare = Math.max(0, asked * left - words)
  const whole = Math.max(SCREEN, words / left, asked)
  const rows = layers.map(({ need, least, share, widest }, i) => {
    const more = i ? 0 : spare, tall = share ? Math.max(need, share * whole) : need + more
    return { tall, part: share * widest, widest, css: share ? `minmax(min-content, ${Math.round(tall)}px)` : `minmax(${Math.round(more ? tall : least)}px, auto)` }
  })
  const all = Math.max(SCREEN, total(rows.map(r => r.tall)))
  return { css: rows.map(r => r.css).join(' ') || 'none', across: rows.map(r => Math.min(r.widest, (r.part * all) / r.tall)) }
}
