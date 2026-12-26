/** Words and drops: the small drawings that change while the window stays. */

import { randomOf } from '../kit/seeds'
import { sheet, type Sheet } from '../kit/sheets'
import { MARGIN } from './cartoon'
import { FACE } from './fonts'
import { FOOT_FONT, type Foot } from './foot'
import type { WaxRule } from './scales'
import { EDGE_GLASS, type Pane, type WindowPlan } from './window'

const LETTERS = '#0f0'
const DIM_LETTERS = '#0a0'
const SHADE = '#f00'

/** One strip of the window with its words: red the shade around them, green the letters. Its top is at `y` of the window. */
export interface Etching extends Sheet { readonly y: number }

function strip(plan: WindowPlan, y: number, h: number, scale: number): Etching {
  // Whole pixels, so that a strip can take the place of the one before it.
  const from = Math.floor((y + MARGIN) * scale) / scale, to = Math.ceil((y + h + MARGIN) * scale) / scale
  const drawn = sheet(plan.w + 2 * MARGIN, to - from, scale), c = drawn.context
  c.fillStyle = '#000'
  c.fillRect(0, 0, plan.w + 2 * MARGIN, to - from)
  c.translate(MARGIN, MARGIN - from)
  c.fillStyle = LETTERS
  c.shadowColor = SHADE
  c.shadowBlur = 11 * scale
  return { ...drawn, y: from }
}

function centred(c: OffscreenCanvasRenderingContext2D, text: string, x: number, y: number): void {
  const m = c.measureText(text)
  c.fillText(text, x, y + (m.actualBoundingBoxAscent - m.actualBoundingBoxDescent) / 2)
}

export function etchPane(plan: WindowPlan, pane: Pane, scale: number): Etching {
  const drawn = strip(plan, pane.y, pane.h, scale), c = drawn.context, { word, number } = pane
  if (pane.glow === 'off') c.fillStyle = DIM_LETTERS
  c.font = `800 ${word.size}px ${FACE.korean}`
  c.textBaseline = 'middle'
  word.lines.forEach((line, i) => { c.fillText(line, 26, pane.cy + (i - (word.lines.length - 1) / 2) * word.size * 1.14 + 1) })
  c.font = `700 ${number.size}px ${FACE.number}`
  c.textBaseline = 'alphabetic'
  c.textAlign = 'right'
  centred(c, number.text, plan.w - EDGE_GLASS - 11, pane.cy)
  return drawn
}

export function etchFoot(plan: WindowPlan, foot: Foot, scale: number): Etching {
  const drawn = strip(plan, foot.y, foot.h, scale), c = drawn.context
  c.font = FOOT_FONT
  c.fillStyle = DIM_LETTERS
  c.textBaseline = 'alphabetic'
  for (const { text, x, y } of foot.words) centred(c, text, x, foot.y + y)
  return drawn
}

export interface Drop { readonly w: number; readonly h: number; readonly colour: Sheet; readonly shape: Sheet }

const heat = (t: number): string => `oklch(${0.83 - 0.27 * t} ${0.14 + 0.09 * t} ${78 - 70 * t})`

/** Room around the wax for its soft edge. */
export const WAX_PAD = 10

/** Wax that ran down from a bar of this length. The same length has the same heat, in a large row and in a small one. */
export function meltedWax(keeper: string, length: number, full: WaxRule['full'], large: boolean, scale: number): Drop {
  const thick = large ? 27 : 12, fall = large ? 46 : 17
  const w = length + 2 * WAX_PAD, h = thick + fall + 2 * WAX_PAD
  const colour = sheet(w, h, scale), shape = sheet(w, h, scale), a = colour.context, s = shape.context, r = randomOf(keeper)
  const shade = a.createLinearGradient(WAX_PAD, 0, WAX_PAD + full, 0)
  for (const t of [0, 0.25, 0.5, 0.75, 1]) shade.addColorStop(t, heat(t ** 0.85))
  a.fillStyle = shade
  a.fillRect(0, 0, w, h)
  s.fillStyle = s.strokeStyle = '#fff'
  s.lineCap = 'round'
  s.beginPath()
  s.roundRect(WAX_PAD, WAX_PAD, length, thick, thick * 0.46)
  s.fill()
  // Each drop keeps its place while the bar grows past it.
  let x = WAX_PAD + (large ? 9 : 5)
  while (x < WAX_PAD + length - (large ? 5 : 3)) {
    const wide = (large ? 7 : 4) * (0.75 + r() * 0.75), drop = r() ** 1.9 * (large ? 36 : 12) + (large ? 3 : 1), end = WAX_PAD + thick + drop
    s.lineWidth = wide
    s.beginPath()
    s.moveTo(x, WAX_PAD + thick * 0.5)
    s.lineTo(x, end)
    s.stroke()
    if (drop > (large ? 12 : 5)) { s.beginPath(); s.arc(x, end, wide * 0.68, 0, 7); s.fill() }
    x += wide + (large ? 3 : 1.6) + r() * (large ? 9 : 4)
  }
  return { w, h, colour, shape }
}

export const SEAL = 64

/** The seal on a letter, pressed by hand. A letter that this person may not answer has a grey one. */
export function sealWax(letter: string, mine: boolean, scale: number): Drop {
  const colour = sheet(SEAL, SEAL, scale), shape = sheet(SEAL, SEAL, scale), a = colour.context, s = shape.context, r = randomOf(letter)
  a.fillStyle = mine ? 'oklch(0.5 0.2 22)' : 'oklch(0.45 0.03 40)'
  a.fillRect(0, 0, SEAL, SEAL)
  const points = Array.from({ length: 11 }, (_, i) => {
    const angle = i / 11 * 2 * Math.PI, far = 20 + r() * 5.5
    return [SEAL / 2 + Math.cos(angle) * far * 1.06, SEAL / 2 + Math.sin(angle) * far] as const
  })
  s.fillStyle = '#fff'
  s.beginPath()
  points.forEach(([x, y], i) => {
    const [nx, ny] = points[(i + 1) % points.length] ?? [x, y]
    if (i === 0) s.moveTo((x + nx) / 2, (y + ny) / 2)
    const [fx, fy] = points[(i + 2) % points.length] ?? [nx, ny]
    s.quadraticCurveTo(nx, ny, (nx + fx) / 2, (ny + fy) / 2)
  })
  s.closePath()
  s.fill()
  return { w: SEAL, h: SEAL, colour, shape }
}
