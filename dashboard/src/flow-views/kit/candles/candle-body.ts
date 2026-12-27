/**
 * One Keeper as a flat vector candle: its wax, horns and face. Lengths are in the portrait's own units, the wax stands
 * on y = 0 and y goes down.
 */

import type { Candle, Drip, Flame, HornColour, Wax } from '../../candle'
import { at, oval, round as r, type Pen } from './pen'
import { INK, mix } from './tints'

const WAX: Record<Wax, string> = {
  ivory: '#fcf0da', peach: '#ffd0b8', mint: '#b2f0ce', lavender: '#d8c6ff', sky: '#b2daff', butter: '#ffe48a', rose: '#ffb0c8', charcoal: '#544e68',
}
const HORN: Record<HornColour, string> = { crimson: '#d6304a', soot: '#5c4a6e', brass: '#f2b030', bone: '#f6e8ce', blossom: '#f67098' }
/** The outer and the inner colour of a flame. */
const FLAME: Record<Flame, readonly [string, string]> = {
  ember: ['#ff8020', '#ffe26e'], azure: ['#4096ff', '#cdecff'], jade: ['#2ad682', '#d0ffd8'], violet: ['#a45cff', '#ecd6ff'], pink: ['#ff549e', '#ffd4e8'], gold: ['#ffba1c', '#fff6ba'],
}

/** A candle nobody has described yet. */
export const PLAIN: Candle = {
  style: 'classic', wax: 'ivory', halfWidth: 0.29, halfHeight: 0.4, corner: 0.1, drips: [], flame: 'ember', flameSize: 1, flameLean: 0, twinFlame: false,
  horns: 'nub', hornColour: 'soot', hornLength: 0.9, eyes: 'dot', mouth: 'flat', blush: false, wears: null,
}

export interface Tones {
  readonly wax: string
  readonly shade: string
  readonly gloss: string
  readonly horn: string
  readonly flame: string
  readonly heart: string
  readonly eye: string
  readonly glint: string
  readonly dark: boolean
}

export function tonesOf({ style, wax: kind, hornColour, flame: burns }: Candle): Tones {
  let wax = WAX[kind], horn = HORN[hornColour], [flame, heart] = FLAME[burns]
  const dark = kind === 'charcoal'
  if (style === 'gothic') { wax = mix(wax, '#de9e76', dark ? 0.12 : 0.24); flame = mix(flame, '#ffb096', 0.3); heart = '#fff6d6'; horn = mix(horn, '#b078be', 0.34) }
  if (style === 'gore') { wax = mix(wax, '#f07654', 0.34); flame = mix(flame, '#ff3a24', 0.6); heart = '#ffd678'; horn = mix(horn, '#781e36', 0.42) }
  return { wax, horn, flame, heart, dark, shade: mix(wax, '#60145c', dark ? 0.4 : 0.27), gloss: mix(wax, '#fffff6', dark ? 0.22 : 0.55), eye: dark ? '#fff2e2' : INK, glint: dark ? INK : '#ffffff' }
}

/** What the parts of a candle stand on. */
export interface Frame {
  readonly candle: Candle
  readonly tones: Tones
  /** Half its width. */
  readonly w: number
  readonly tall: number
  /** The top edge, above the ground and so below zero. */
  readonly top: number
  /** The scale of its face, and the height of its eyes. */
  readonly s: number
  readonly eyes: number
  /** The ink line, thick and thin. */
  readonly line: number
  readonly thin: number
  readonly asleep: boolean
  /** Nobody can say what it does: a shape without a face. */
  readonly faceless: boolean
}

/** `burnt` is how much of its height a long turn has eaten. */
export function frameOf(candle: Candle, k: number, asleep: boolean, burnt: number, faceless = false): Frame {
  const w = candle.halfWidth, tall = 2 * candle.halfHeight * (1 - burnt), s = Math.min(w / 0.3 * 0.95, (tall - 0.1) / 0.62), line = Math.max(2 / k, 0.032)
  return { candle, tones: tonesOf(candle), w, tall, top: -tall, s, eyes: -tall + 0.3 * s + 0.05, line, thin: line * 0.72, asleep, faceless }
}

function horns(pen: Pen, { candle, tones, w, top, line }: Frame): void {
  const long = candle.hornLength, x = w * 0.68, y = top + 0.05, shade = mix(tones.horn, '#3c0032', 0.34)
  const spike = (m: number, half: number, tip: number, up: number, bend: number) => {
    const p = (dx: number, py: number) => `${r(m * (x + dx))} ${r(py)}`, my = y - up / 2, ty = y - up
    pen.shape(`M${p(-half, y)}Q${p(-half + bend, my)} ${p(tip, ty)}Q${p(half + bend * 1.4, my)} ${p(half, y)}Z`, tones.horn, line)
    pen.shape(`M${p(half * 0.1, y)}Q${p(half * 0.35 + bend * 1.2, my)} ${p(tip, ty)}Q${p(half + bend * 1.4, my)} ${p(half, y)}Z`, shade)
  }
  switch (candle.horns) {
    case 'nub': for (const m of [-1, 1]) spike(m, 0.075, 0.06, 0.23 * long, 0.015); return
    case 'long': for (const m of [-1, 1]) spike(m, 0.075, 0.11, 0.36 * long, 0.02); return
    case 'one': spike(-1, 0.085, 0.09, 0.4 * long, 0.02); return
    case 'ram': for (const m of [-1, 1]) {
      const a = w - 0.06, kx = w + 0.1 * long, ky = top - 0.14 * long, ex = w + 0.15 * long, p = (px: number, py: number) => `${r(m * px)} ${r(py)}`
      pen.shape(`M${p(a - 0.06, top + 0.04)}Q${p(a + 0.02, ky - 0.06)} ${p(kx, ky - 0.02)}Q${p(kx + 0.1, ky + 0.03)} ${p(ex, top + 0.1)}Q${p(kx + 0.005, ky + 0.1)} ${p(kx - 0.02, ky + 0.085)}Q${p(a + 0.04, ky + 0.1)} ${p(a + 0.06, top + 0.08)}Z`, tones.horn, line)
    }
  }
}

/** The lower edge of the molten lip with its drips, from left to right. */
function lip(w: number, top: number, depth: number, drips: readonly Drip[]): string {
  const kept: Drip[] = []
  for (const drip of [...drips].sort((a, b) => a.x - b.x)) {
    const last = kept.at(-1)
    if (last !== undefined && drip.x - last.x < (last.width + drip.width) * 1.15 + 0.02) { if (drip.length > last.length) kept[kept.length - 1] = drip } else kept.push(drip)
  }
  let d = '', x = -w
  for (const { x: middle, length, width } of kept) {
    const half = width * 1.15, a = Math.max(-w, middle - half), b = Math.min(w, middle + half), end = r(top + depth + length - half)
    if (a > x + 0.01) d += `Q${r((x + a) / 2)} ${r(top + depth * 1.5)} ${r(a)} ${r(top + depth)}`
    d += `L${r(a)} ${end}A${r((b - a) / 2)} ${r(half)} 0 0 0 ${r(b)} ${end}L${r(b)} ${r(top + depth)}`
    x = b
  }
  return x < w - 0.01 ? `${d}Q${r((x + w) / 2)} ${r(top + depth * 1.6)} ${r(w)} ${r(top + depth * 0.8)}` : d
}

function body(pen: Pen, { candle, tones, w, tall, top, line, thin }: Frame): void {
  const c = Math.min(candle.corner, tall / 3), gore = candle.style === 'gore'
  const wall = `M${r(-w)} ${r(top + c)}Q${r(-w)} ${r(top)} ${r(-w + c)} ${r(top)}Q${r(-w * 0.3)} ${r(top + 0.035)} ${r(w * 0.1)} ${r(top + 0.02)}T${r(w - c)} ${r(top)}Q${r(w)} ${r(top)} ${r(w)} ${r(top + c)}V${r(-c)}Q${r(w)} 0 ${r(w - c)} 0H${r(-w + c)}Q${r(-w)} 0 ${r(-w)} ${r(-c)}Z`
  pen.shape(wall, tones.wax)
  pen.inside(wall, () => {
    pen.shape(`M${r(w * 0.46)} ${r(top - 0.1)}Q${r(w * 0.3)} ${r(top * 0.5)} ${r(w * 0.52)} ${r(-tall * 0.16)}Q${r(w * 0.2)} ${r(-tall * 0.06)} ${r(-w)} ${r(-tall * 0.07)}V.1H${r(w + 0.1)}V${r(top - 0.1)}Z`, tones.shade)
    if (candle.style === 'gothic') {
      let d = `M${r(-w)} .1`
      for (let i = 0; i <= 7; i++) { const x = -w + 2 * w * i / 7, up = tall * (0.1 + 0.13 * Math.abs(Math.sin(i * 2.3 + candle.corner * 90))); d += `L${r(x - w / 14)} ${r(-tall * 0.05)}L${r(x)} ${r(-up)}` }
      pen.shape(`${d}L${r(w + 0.1)} .1Z`, mix(tones.wax, '#cc4e16', 0.62))
    }
    pen.stroke(`M${r(-w * 0.8)} ${r(top + 0.26)}V${r(-tall * 0.2)}`, tones.gloss, 0.055)
    const depth = gore ? 0.1 : 0.055
    const drips = gore ? [...candle.drips, { x: -w * 0.82, length: 0.2 + candle.corner * 0.7, width: 0.04 }, { x: w * 0.8, length: 0.27 - candle.corner, width: 0.045 }, { x: w * 0.05, length: 0.06, width: 0.035 }] : candle.drips
    pen.shape(`M${r(-w - 0.1)} ${r(top - 0.1)}V${r(top + depth * 0.8)}L${r(-w)} ${r(top + depth * 0.8)}${lip(w, top, depth, drips)}L${r(w + 0.1)} ${r(top + depth * 0.8)}V${r(top - 0.1)}Z`, gore ? '#c70f2f' : tones.gloss, thin)
    if (gore) pen.stroke(`M${r(-w * 0.5)} ${r(top + 0.04)}H0`, '#ff5a6e', 0.028)
  })
  pen.stroke(wall, INK, line)
}

function eye(pen: Pen, { candle, tones, s, eyes: y, asleep, line }: Frame, x: number, right: boolean): void {
  const width = Math.max(line * 0.8, 0.032 * s), arc = (up: number) => pen.stroke(at(x, y, s, `M-.075 ${0.03 * up}Q0 ${-0.075 * up} .075 ${0.03 * up}`), tones.eye, width)
  if (asleep) { arc(-1); return }
  const open = (size: number) => {
    pen.shape(oval(x, y, 0.066 * s * size, 0.1 * s * size), tones.eye)
    pen.shape(oval(x - 0.02 * s, y - 0.043 * s, 0.027 * s * size), tones.glint)
    if (size > 1.1) pen.shape(oval(x + 0.026 * s, y + 0.045 * s, 0.014 * s * size), tones.glint)
  }
  switch (candle.eyes) {
    case 'happy': arc(1); return
    case 'wink': if (right) arc(1); else open(1.05); return
    case 'sleepy':
      pen.stroke(at(x, y, s, 'M-.08 -.004L.08 -.004'), tones.eye, width)
      pen.shape(at(x, y, s, 'M-.064 0C-.06 .09 .06 .09 .064 0Z'), tones.eye)
      return
    case 'dot':
      pen.shape(oval(x, y, 0.056 * s), tones.eye)
      pen.shape(oval(x - 0.018 * s, y - 0.02 * s, 0.019 * s), tones.glint)
      return
    case 'sparkle': open(1.28); return
    case 'bean': open(1.05)
  }
}

function mouth(pen: Pen, { candle, tones, s, eyes, asleep, line }: Frame): void {
  const colour = tones.dark ? '#ff8fae' : '#8e1638', y = eyes + 0.2 * s, draw = (d: string) => pen.stroke(at(0, y, s, d), colour, Math.max(line * 0.7, 0.026 * s))
  if (asleep) { pen.shape(oval(0, y, 0.024 * s, 0.02 * s), colour); return }
  const smile = 'M-.055 -.01Q0 .065 .055 -.01'
  switch (candle.mouth) {
    case 'w': draw('M-.06 0Q-.03 .05 0 0Q.03 .05 .06 0'); return
    case 'smile': draw(smile); return
    case 'fang': pen.shape(at(0, y, s, 'M.012 .018L.032 .085L.054 .008Z'), '#ffffff'); draw(smile); return
    case 'o': pen.shape(oval(0, y + 0.01 * s, 0.032 * s, 0.042 * s), colour); return
    case 'flat': draw('M-.045 0L.045 0')
  }
}

export function drawBody(pen: Pen, frame: Frame): void {
  const { candle, s, eyes } = frame
  horns(pen, frame)
  body(pen, frame)
  if (frame.faceless) return
  if (candle.blush) for (const m of [-1, 1]) pen.shape(oval(m * 0.3 * s, eyes + 0.15 * s, 0.066 * s, 0.036 * s), candle.style === 'gore' ? '#c7284a' : '#ff6f95')
  for (const m of [-1, 1]) eye(pen, frame, m * 0.19 * s, m === 1)
  mouth(pen, frame)
}
