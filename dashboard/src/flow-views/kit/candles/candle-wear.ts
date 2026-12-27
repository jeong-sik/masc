/** What a candle wears, in the same thick ink. */

import type { Candle } from '../../candle'
import type { Frame } from './candle-body'
import { at, box, oval, round as r, type Pen } from './pen'
import { INK, mix } from './tints'

type Wears = NonNullable<Candle['wears']>
type Draw = (pen: Pen, frame: Frame) => void
const nothing: Draw = () => {}
const both = [-1, 1] as const

const dish = (colour: string, rim?: string): Draw => (pen, { w, line }) => {
  const rx = w + 0.15
  pen.shape(oval(0, 0.035, rx, 0.075), mix(colour, '#3c0a3c', 0.45), line)
  pen.shape(oval(0, 0.015, rx * 0.96, 0.0525), colour)
  if (rim !== undefined) pen.stroke(oval(0, 0.015, rx * 0.8, 0.04), rim, 0.018)
}

const BASE: Record<Wears['base'], Draw> = {
  no_dish: nothing, dish_gilt: dish('#ecb242'), dish_silver: dish('#c4c4de'), dish_oak: dish('#ba703e'), dish_jade: dish('#45bd8a', '#a6f2cc'), dish_porcelain: dish('#f4f4ff', '#3f74e0'),
}

const wing = (pen: Pen, { w, tall, line }: Frame, draw: (m: number, y: number) => void) => { for (const m of both) pen.turned(m * w * 0.9, -tall * 0.55, 0, () => { draw(m, line) }) }

const BACK: Record<Wears['back'], Draw> = {
  bare_back: nothing,
  leaf_wings: (pen, frame) => wing(pen, frame, (m, line) => {
    pen.shape(at(0, 0, 1, `M0 .02C${m * 0.1} -.3 ${m * 0.34} -.34 ${m * 0.4} -.26C${m * 0.42} -.08 ${m * 0.24} .08 0 .02Z`), '#5bc24a', line)
    pen.shape(at(0, 0, 1, `M0 .06C${m * 0.12} 0 ${m * 0.28} .04 ${m * 0.3} .14C${m * 0.2} .24 ${m * 0.06} .2 0 .06Z`), '#3f9d3a', line)
    pen.stroke(at(0, 0, 1, `M${m * 0.04} 0Q${m * 0.2} -.1 ${m * 0.34} -.22`), '#c8f59a', 0.02)
  }),
  moth_wings: (pen, frame) => wing(pen, frame, (m, line) => {
    pen.shape(at(0, 0, 1, `M0 .02C${m * 0.06} -.32 ${m * 0.4} -.36 ${m * 0.42} -.2C${m * 0.4} -.02 ${m * 0.2} .1 0 .02Z`), '#e8a56a', line)
    pen.shape(at(0, 0, 1, `M0 .06C${m * 0.14} .02 ${m * 0.3} .06 ${m * 0.28} .18C${m * 0.18} .28 ${m * 0.04} .2 0 .06Z`), '#c97a4c', line)
    pen.shape(oval(m * 0.28, -0.18, 0.062), INK)
    pen.shape(oval(m * 0.28, -0.18, 0.034), '#ffe9a8')
  }),
  satchel: (pen, { w, tall, line }) => { pen.shape(at(w, -tall * 0.3, 1, 'M-.02 -.12L.13 -.1L.14 .14L-.02 .16Z'), '#8b4a26', line) },
}

/** The part of a satchel that lies over the wax. */
const strap: Draw = (pen, { candle, w, tall, top, line, thin }) => {
  if (candle.wears?.back !== 'satchel') return
  const d = `M${r(-w * 0.86)} ${r(top + 0.12)}Q${r(w * 0.1)} ${r(-tall * 0.34)} ${r(w)} ${r(-tall * 0.28)}`
  pen.stroke(d, INK, 0.075)
  pen.stroke(d, '#a65c30', 0.075 - line)
  pen.shape(at(w, -tall * 0.3, 1, 'M-.13 -.05L.09 -.05L.09 .13L-.13 .13Z'), '#a65c30', line)
  pen.shape(at(w, -tall * 0.3, 1, 'M-.13 -.05L.09 -.05L.07 .04L-.11 .04Z'), '#c9793f', thin)
  pen.shape(oval(w - 0.02, -tall * 0.3 + 0.045, 0.022), '#ffd25a')
}

const lens = (pen: Pen, { s, eyes, line }: Frame, m: number, colour = INK) => { pen.stroke(oval(m * 0.19 * s, eyes, 0.125 * s), colour, line) }

const FACE: Record<Wears['face'], Draw> = {
  bare_face: nothing,
  glasses: (pen, frame) => {
    const { s, w, eyes, line } = frame
    for (const m of both) lens(pen, frame, m)
    pen.stroke(`M${r(-0.065 * s)} ${r(eyes)}H${r(0.065 * s)}M${r(-0.315 * s)} ${r(eyes)}L${r(-w)} ${r(eyes - 0.03 * s)}M${r(0.315 * s)} ${r(eyes)}L${r(w)} ${r(eyes - 0.03 * s)}`, INK, line)
  },
  shades: (pen, { s, w, eyes }) => {
    pen.shape(box(-w, eyes - 0.08 * s, 2 * w, 0.06 * s, 0.01), INK)
    for (const m of both) pen.shape(at(m * 0.19 * s, eyes, s, 'M-.15 -.06L.15 -.06Q.15 .1 0 .1Q-.15 .1 -.15 -.06Z'), INK)
    for (const m of both) pen.stroke(at(m * 0.19 * s, eyes, s, 'M-.08 -.015L-.01 -.015'), '#ff4a68', 0.03 * s)
  },
  eye_patch: (pen, { s, w, eyes }) => {
    pen.stroke(`M${r(-w)} ${r(eyes - 0.16 * s)}L${r(w)} ${r(eyes - 0.02 * s)}`, INK, 0.035 * s)
    pen.shape(oval(0.19 * s, eyes + 0.005, 0.105 * s), INK)
  },
  plaster: (pen, { s, eyes, thin }) => pen.turned(0.29 * s, eyes + 0.14 * s, -14, () => {
    pen.shape(box(-0.08 * s, -0.036 * s, 0.16 * s, 0.072 * s, 0.03 * s), '#ffe0b0', thin)
    pen.shape(box(-0.025 * s, -0.022 * s, 0.05 * s, 0.044 * s, 0.008 * s), '#e9ab78')
  }),
  freckles: (pen, { s, eyes }) => { for (const [x, y] of [[0.14, 0.15], [0.19, 0.18], [0.24, 0.145]] as const) for (const m of both) pen.shape(oval(m * x * s, eyes + y * s, 0.016 * s), '#a0405a') },
  beard: (pen, { s, w, eyes, thin }) => {
    const y = eyes + 0.3 * s, x = w / s
    pen.shape(at(0, y, s, `M${-x} -.02Q0 .06 ${x} -.02L${x} .1Q${x * 0.85} .2 ${x * 0.6} .15Q${x * 0.4} .28 ${x * 0.2} .2Q0 .31 ${-x * 0.2} .2Q${-x * 0.4} .28 ${-x * 0.6} .15Q${-x * 0.85} .2 ${-x} .1Z`), '#9a5b3a', thin)
    pen.shape(at(0, eyes, s, 'M0 .12Q-.1 .1 -.19 .2Q-.08 .2 0 .155Q.08 .2 .19 .2Q.1 .1 0 .12Z'), '#9a5b3a', thin)
  },
  monocle: (pen, frame) => {
    const { s, w, eyes, line } = frame
    lens(pen, frame, 1)
    pen.stroke(oval(0.19 * s, eyes, 0.125 * s), '#ffc531', line * 0.5)
    pen.stroke(at(0.19 * s, eyes, s, `M.1 .08Q.16 .24 ${r(w / s - 0.19)} .3`), '#ffc531', 0.022)
  },
}

const neckOf = ({ eyes, s }: Frame): number => Math.min(eyes + 0.4 * s, -0.09)

const NECK: Record<Wears['neck'], Draw> = {
  bare_neck: nothing,
  scarf: (pen, frame) => {
    const { w, line } = frame, y = neckOf(frame)
    pen.shape(at(w * 0.4, y, 1, 'M0 0L.02 .17L.14 .15L.12 0Z'), '#a80f30', line)
    pen.shape(box(-w - 0.03, y - 0.055, 2 * w + 0.06, 0.11, 0.045), '#e3284a', line)
  },
  bow_tie: (pen, frame) => {
    const y = neckOf(frame)
    pen.shape(at(0, y, 1, 'M0 0Q-.12 -.13 -.2 -.06L-.2 .06Q-.12 .13 0 0Q.12 -.13 .2 -.06L.2 .06Q.12 .13 0 0Z'), '#4152d8', frame.line)
    pen.shape(oval(0, y, 0.05), '#26318f', frame.line)
  },
  medal: (pen, frame) => {
    const { w, line } = frame, y = neckOf(frame), ribbon = `M${r(-w * 0.6)} ${r(y - 0.09)}L0 ${r(y + 0.05)}L${r(w * 0.6)} ${r(y - 0.09)}`
    pen.stroke(ribbon, INK, 0.1)
    pen.stroke(ribbon, '#e3284a', 0.055)
    pen.shape(oval(0, y + 0.08, 0.105), '#ffbe2e', line)
    pen.shape(oval(0, y + 0.08, 0.05), '#d98a12')
  },
  pearl_collar: (pen, frame) => {
    const { w, thin } = frame, y = neckOf(frame)
    for (let i = -3; i <= 3; i++) {
      const x = i / 3.2 * w, down = 0.05 * (1 - (i / 3.2) ** 2)
      pen.shape(oval(x, y + down, 0.048), '#fff4f0', thin)
      pen.shape(oval(x - 0.014, y + down - 0.014, 0.014), '#ffffff')
    }
    pen.shape(oval(0, y + 0.13, 0.036), '#ff97c4', thin)
  },
}

const HEAD: Record<Wears['head'], Draw> = {
  bare_head: nothing,
  bow: (pen, { w, top, line }) => pen.turned(-w * 0.5, top + 0.03, -10, () => {
    pen.shape('M0 0Q-.09 -.12 -.16 -.05Q-.17 .07 0 0Q.09 -.12 .16 -.05Q.17 .07 0 0Z', '#ff5f9c', line)
    pen.shape(oval(0, 0, 0.036), '#c71f60')
  }),
  crown: (pen, { top, line }) => {
    pen.shape(at(0, top, 1, 'M-.17 .08L-.17 -.06L-.085 0L0 -.1L.085 0L.17 -.06L.17 .08Z'), '#ffc531', line)
    pen.shape(oval(0, top + 0.03, 0.026), '#e3284a')
  },
  beanie: (pen, { w, top, line }) => {
    pen.shape(at(0, top, 1, `M${r(-w * 0.62)} .1Q${r(-w * 0.6)} -.13 0 -.13Q${r(w * 0.6)} -.13 ${r(w * 0.62)} .1Z`), '#7a56d6', line)
    pen.shape(box(-w * 0.74, top + 0.05, w * 1.48, 0.1, 0.04), '#5a3bb0', line)
  },
  beret: (pen, { w, top, line, thin }) => pen.turned(-w * 0.12, top + 0.02, -9, () => {
    pen.shape(at(0, 0, 1, `M${r(-w * 0.86)} .02C${r(-w * 1.05)} -.16 ${r(-w * 0.1)} -.2 ${r(w * 0.5)} -.12C${r(w * 0.86)} -.06 ${r(w * 0.7)} .06 ${r(w * 0.4)} .06L${r(-w * 0.6)} .07Z`), '#1f8fa0', line)
    pen.stroke(at(0, 0, 1, `M${r(-w * 0.55)} .055L${r(w * 0.4)} .05`), '#0f5a68', thin * 1.6)
    pen.stroke('M-.02 -.15L.01 -.21', INK, 0.045)
  }),
  sprout: (pen, { w, top, line, thin }) => {
    const x = -w * 0.52
    pen.stroke(at(x, top, 1, 'M0 .05Q.01 -.05 0 -.12'), INK, 0.07)
    pen.stroke(at(x, top, 1, 'M0 .05Q.01 -.05 0 -.12'), '#5bc24a', 0.036)
    pen.shape(at(x, top, 1, 'M0 -.11C-.04 -.25 -.16 -.24 -.19 -.19C-.16 -.08 -.06 -.06 0 -.11Z'), '#7ee05e', line)
    pen.shape(at(x, top, 1, 'M0 -.11C.02 -.23 .13 -.26 .17 -.21C.15 -.11 .07 -.07 0 -.11Z'), '#4fb548', thin * 1.2)
  },
}

/** Where the right hand of a candle would be. */
const held = ({ w, tall }: Frame): readonly [number, number] => [w + 0.07, -tall * 0.42]

const HAND: Record<Wears['hand'], Draw> = {
  empty_hand: nothing,
  book: (pen, frame) => pen.turned(...held(frame), 6, () => {
    pen.shape(box(-0.14, -0.13, 0.3, 0.26, 0.02), '#c3203c', frame.line)
    pen.shape(box(0.09, -0.1, 0.055, 0.2, 0.005), '#ffeccb')
    pen.stroke('M-.08 -.12V.12', '#6d0a20', frame.thin)
  }),
  mug: (pen, frame) => pen.turned(...held(frame), 0, () => {
    pen.stroke('M.09 -.06Q.22 -.06 .19 .02Q.17 .08 .09 .07', INK, frame.line)
    pen.shape(box(-0.09, -0.13, 0.19, 0.26, 0.035), '#3aa0c8', frame.line)
    pen.shape(oval(0.005, -0.12, 0.085, 0.028), '#d8f2ff')
  }),
  quill: (pen, frame) => pen.turned(...held(frame), 16, () => {
    pen.shape('M0 .2Q-.12 -.02 .01 -.25Q.14 -.04 0 .2Z', '#fff0d6', frame.line)
    pen.stroke('M0 .24V-.14', INK, frame.thin)
  }),
  lantern: (pen, frame) => pen.turned(...held(frame), 0, () => {
    pen.stroke('M-.05 -.13Q0 -.26 .07 -.13', INK, frame.line)
    pen.shape('M-.08 -.1L.1 -.1L.12 .12L-.1 .12Z', '#ffcf4a', frame.line)
    pen.shape('M.01 .08Q-.05 .03 .01 -.06Q.07 .03 .01 .08Z', '#fff7d0')
    pen.shape(box(-0.1, -0.155, 0.22, 0.06, 0.02), '#5c4a6e', frame.thin)
    pen.shape(box(-0.12, 0.1, 0.26, 0.055, 0.02), '#5c4a6e', frame.thin)
  }),
  hourglass: (pen, frame) => pen.turned(...held(frame), 8, () => {
    pen.shape('M-.09 -.14L.1 -.14Q.1 -.04 .02 0Q.1 .04 .1 .14L-.09 .14Q-.09 .04 -.01 0Q-.09 -.04 -.09 -.14Z', '#d8f2ff', frame.line)
    pen.shape('M-.07 .12Q-.03 .05 .005 .04Q.04 .05 .08 .12Z', '#ffb01f')
    for (const y of [-0.18, 0.125]) pen.shape(box(-0.12, y, 0.25, 0.055, 0.02), '#ba703e', frame.thin)
  }),
}

export function drawBehind(pen: Pen, frame: Frame): void {
  const { wears } = frame.candle
  if (wears === null) return
  BASE[wears.base](pen, frame)
  BACK[wears.back](pen, frame)
}

export function drawOver(pen: Pen, frame: Frame): void {
  const { wears } = frame.candle
  if (wears === null) return
  strap(pen, frame)
  FACE[wears.face](pen, frame)
  NECK[wears.neck](pen, frame)
  HEAD[wears.head](pen, frame)
  HAND[wears.hand](pen, frame)
}
