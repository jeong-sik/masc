/** Candles drawn once and shown many times. */

import type { Candle } from '../candle'
import { sheet } from '../kit/sheets'
import { drawBody, frameOf, PLAIN, tonesOf } from './candle-body'
import { drawBehind, drawOver } from './candle-wear'
import { penOn } from './pen'
import { dusk, INK, mix } from './tints'

/** Burning; its flame out; and as the gallery and the crypt show it, darker the deeper it sleeps. */
export type Mood = 'awake' | 'out' | 'gallery' | 'crypt' | 'ghost'
/** Besides the common one: a face with its eyes closed for a moment, and one the light has left. */
export type Look = 'plain' | 'blink' | 'shade'

export interface Sprite {
  readonly canvas: OffscreenCanvas
  /** The place on the canvas, in CSS pixels, of the middle of the candle's foot. */
  readonly foot: { readonly x: number; readonly y: number }
  readonly width: number
  readonly height: number
}

export interface Body {
  /** Half its width and its height in pixels, without horns and hands. */
  readonly half: number
  readonly tall: number
}

const SIDE = 0.42, OVER = 0.62, UNDER = 0.16
/** A long turn eats its candle down by this much at most. */
const MOST_BURNT = 0.24
const STEPS_BURNT = 4
const MOST_KEPT = 700, SHADE = '#2a0b2a'

export const burntBy = (full: number): number => Math.round(full * STEPS_BURNT) / STEPS_BURNT * MOST_BURNT

export function bodyOf(candle: Candle | null, k: number, burnt = 0): Body {
  const { halfWidth, halfHeight } = candle ?? PLAIN
  return { half: halfWidth * k, tall: 2 * halfHeight * (1 - burnt) * k }
}

const TONE: Record<Mood, (colour: string) => string> = {
  awake: (c) => c,
  out: (c) => dusk(c, 0.06),
  gallery: (c) => dusk(c, 0.22),
  crypt: (c) => dusk(c, 0.34),
  ghost: (c) => c === INK ? c : mix(dusk(c, 0.1), '#3d1c55', 0.86),
}

export interface Sprites {
  readonly of: (keeper: string, k: number, mood: Mood, burnt?: number, look?: Look) => Sprite
  readonly flameOf: (keeper: string) => { readonly outer: string; readonly heart: string; readonly size: number; readonly lean: number; readonly twin: boolean }
  /** Forgets the candles, after more of them are known or the pixels are finer. */
  readonly forget: (scale: number) => void
}

export function spritesOf(candleOf: (keeper: string) => Candle | null): Sprites {
  let made = new Map<string, Sprite>(), scale = 1

  function draw(candle: Candle, k: number, mood: Mood, burnt: number, look: Look): Sprite {
    const asleep = mood !== 'awake', ghost = mood === 'ghost', frame = frameOf(candle, k, asleep || look === 'blink', burnt, ghost)
    const width = 2 * (frame.w + SIDE) * k, height = (frame.tall + OVER + UNDER) * k, foot = { x: width / 2, y: (frame.tall + OVER) * k }
    const { canvas, context } = sheet(width, height, scale)
    context.translate(foot.x, foot.y)
    context.scale(k, k)
    const pen = penOn(context, look === 'shade' ? (c) => mix(TONE[mood](c), SHADE, c === INK ? 0.4 : 0.8) : TONE[mood])
    drawBehind(pen, frame)
    drawBody(pen, frame)
    if (!ghost) drawOver(pen, frame)
    if (asleep) pen.stroke(`M0 ${frame.top - (candle.wears === null || candle.wears.head === 'bare_head' ? -0.03 : 0.12)}V${frame.top - (candle.wears === null || candle.wears.head === 'bare_head' ? 0.1 : 0.19)}`, INK, 0.05)
    return { canvas, foot, width, height }
  }

  return {
    of(keeper, k, mood, burnt = 0, look = 'plain') {
      const candle = candleOf(keeper), size = Math.round(k), key = `${candle === null ? '' : keeper}|${size}|${mood}|${burnt}|${look}`
      let sprite = made.get(key)
      if (sprite === undefined) {
        // The page is open for hours, and those who come and go would fill it with candles nobody sees.
        if (made.size >= MOST_KEPT) made = new Map()
        sprite = draw(candle ?? PLAIN, size, mood, burnt, look)
        made.set(key, sprite)
      }
      return sprite
    },
    flameOf(keeper) {
      const candle = candleOf(keeper) ?? PLAIN, { flame, heart } = tonesOf(candle)
      return { outer: flame, heart, size: candle.flameSize, lean: candle.flameLean, twin: candle.twinFlame }
    },
    forget(next) { made = new Map(); scale = next },
  }
}
