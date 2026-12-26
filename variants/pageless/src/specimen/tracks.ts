// How tall the layers of a sheet are, so that a colour takes the share of the
// picture that is promised for it, on every screen and however long its words
// come out.
import type { Paint } from './facts.ts'

/** A layer that has room for its words, or takes a share of the whole. */
export interface Track { readonly need: number; readonly share?: number }

/** What is promised is a bound, and pixels are rounded. */
const SAFE = 0.95
/** A promise of up to half the sheet would only make the sheet longer. */
const MOST = 0.3
/** The part of the sheet that is painted with a colour, where one is promised. */
export const partOf = ({ share, isLeast }: Paint): number | undefined => (share === undefined ? undefined : isLeast ? share / SAFE : Math.min(MOST, share * SAFE))

/** A colour that takes less than this has no words on it. */
const SMALL = 0.08
export const isSmall = (paint: Paint): boolean => (partOf(paint) ?? 1) < SMALL

/** How tall each of so many layers is that have no promise, so that together they are about as tall as a screen. */
const SCREEN = 720
export const evenly = (count: number, thin: number, thick: number): number => Math.min(thick, Math.max(thin, SCREEN / Math.max(1, count)))

export const total = (some: readonly number[]): number => some.reduce((a, b) => a + b, 0)
/** All shares together leave at least so much to the rest. */
const LEFT = 0.15

/** How tall each track is. The first is the ground, which has what the others leave, and at least so much. */
export function heights(tracks: readonly Track[], least: number): number[] {
  const parts = total(tracks.map(t => t.share ?? 0)), scale = Math.min(1, (1 - LEFT) / (parts || 1)), [first, ...others] = tracks.map(t => ({ need: t.need, share: (t.share ?? 0) * scale }))
  const plain = total(others.map(t => (t.share ? 0 : t.need))), left = 1 - total(others.map(t => t.share))
  const whole = Math.max((Math.max(first?.need ?? 0, least) + plain) / left, ...others.map(t => (t.share ? t.need / t.share : 0)))
  const rest = others.map(t => (t.share ? t.share * whole : t.need))
  return [whole - total(rest), ...rest]
}

/** Each has room for its words, and all grow together, so that the shares stay. */
export const rowsOf = (tracks: readonly number[]): string => tracks.map(n => `minmax(min-content, ${Math.max(1, Math.round(n))}fr)`).join(' ')
