/** The questions: parchment, held by the Keeper who asks. */

import type { Letter, Plan, Rect } from './plan'
import { bodyOf, type Sprites } from '../kit/candles/sprites'
import type { Candle } from '../candle'
import { DARK, INK, mix } from '../kit/candles/tints'

type Context = CanvasRenderingContext2D

/** Where the words of an open letter begin, from its left edge. */
export const wordsAt = (letter: Letter): number => Math.min(128, letter.w * 0.27)

function sheetPath(x: number, y: number, w: number, h: number): Path2D {
  const l = (part: number) => x + 20 + (w - 40) * part
  return new Path2D(`M${x + 14} ${y + 4}Q${x} ${y + 6} ${x + 4} ${y + 20}V${y + h - 24}Q${x} ${y + h - 4} ${x + 18} ${y + h - 6}L${l(0.27)} ${y + h - 11}L${l(0.53)} ${y + h - 4}L${l(0.8)} ${y + h - 12}L${x + w - 18} ${y + h - 4}Q${x + w} ${y + h - 3} ${x + w - 4} ${y + h - 21}V${y + 17}Q${x + w} ${y + 1} ${x + w - 20} ${y + 3}L${l(0.76)} ${y + 8}L${l(0.48)} ${y + 1}L${l(0.24)} ${y + 7}Z`)
}

function paintSheet(g: Context, { x, y, w, h }: Rect, folded: boolean, on: number): void {
  const sheet = sheetPath(x, y, w, h), tone = (colour: string) => mix(colour, DARK, 0.86 * (1 - on))
  g.fillStyle = INK
  g.lineJoin = 'round'
  g.strokeStyle = INK
  g.lineWidth = folded ? 5 : 7
  g.save(); g.translate(0, folded ? 1 : 3); g.stroke(sheet); g.fill(sheet); g.restore()
  g.fillStyle = tone('#fae8c8')
  g.fill(sheet)
  g.save()
  g.clip(sheet)
  g.fillStyle = tone('#e2b98c')
  g.beginPath(); g.moveTo(x, y); g.lineTo(x + (folded ? 6 : 26), y); g.quadraticCurveTo(x + (folded ? 2 : 14), y + h * 0.6, x + (folded ? 7 : 28), y + h); g.lineTo(x, y + h); g.fill()
  g.fillStyle = tone('#ebcfa4')
  g.beginPath(); g.moveTo(x + w, y); g.lineTo(x + w - (folded ? 5 : 26), y); g.quadraticCurveTo(x + w - (folded ? 2 : 16), y + h * 0.5, x + w - (folded ? 5 : 26), y + h); g.lineTo(x + w, y + h); g.fill()
  g.restore()
}

/** `more` is the light of the sheet that stands for all without room. */
export function paintLetters(g: Context, plan: Plan, sprites: Sprites, candleOf: (keeper: string) => Candle | null, light: { readonly letter: (letter: Letter) => number; readonly more: number }): void {
  if (plan.more !== null) paintSheet(g, plan.more, true, light.more)
  for (const letter of plan.letters) {
    const { x, y, w, h, ask, folded } = letter, on = light.letter(letter)
    paintSheet(g, letter, folded, on)
    const k = folded ? h * 0.62 : h * 0.72, sprite = sprites.of(ask.keeper, k, 'awake'), body = bodyOf(candleOf(ask.keeper), k), cx = folded ? x + w / 2 - 3 : x + wordsAt(letter) * 0.47, foot = y + h - (folded ? 6 : 13)
    g.globalAlpha = 0.25 + 0.75 * on
    g.drawImage(sprite.canvas, cx - sprite.foot.x, foot - sprite.foot.y, sprite.width, sprite.height)
    const top = foot - body.tall
    g.lineCap = 'round'
    g.lineWidth = k * 0.045
    g.beginPath(); g.moveTo(cx, top + 4); g.lineTo(cx, top - k * 0.09); g.stroke()
    g.fillStyle = '#ff7a3c'
    g.beginPath(); g.arc(cx, top - k * 0.1, k * 0.036, 0, Math.PI * 2); g.fill()
    g.globalAlpha = 1
  }
}
