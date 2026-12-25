// A drawing in a few numbers, and how unlike two drawings are. It is made of
// what a person takes in at a glance: the colours and how much of each, where
// the weight of the page lies, and how the words are set. It says nothing of
// which is better.
import { fromHex, toOklab, toRgb } from './colour.ts'
import { type Counts, isFrame } from './eyes/counts.ts'
import type { Facts, Line } from './eyes/page.ts'
import type { Patch } from './eyes/palette.ts'

export type Letterform = 'serif' | 'sans' | 'mono' | 'hand' | 'display'

export interface Shape {
  /** [lightness, a, b, share] of each colour, the widest first. */
  readonly palette: readonly (readonly [number, number, number, number])[]
  /** The weight of the words and boxes in each cell of the first screen, row by row. */
  readonly map: readonly number[]
  readonly title: number
  readonly heavy: number
  readonly form: Letterform
  readonly centred: number
  readonly boxed: number
  readonly round: number
  readonly dense: number
}

const COLUMNS = 12, ROWS = 8

const SERIF = /serif(?! ?sans)|myeongjo|myungjo|batang|hahmlet|diphylleia|song myung|grandiflora|georgia|times|playfair|garamond|lora|fraunces|cormorant|caslon|baskerville|didot|bodoni|명조|바탕/i
const MONO = /mono|courier|menlo|consolas|coding/i
const HAND = /script|hand|pen|brush|melody|gaegu|gamja|dokdo|kirang/i
const DISPLAY = /gasoek|black han|do hyeon|jua|bagel|gugi|moirai|dongle|yeon sung|single day|stylish|cute|poor story|display/i
export const formOf = (family: string): Letterform =>
  MONO.test(family) ? 'mono' : HAND.test(family) ? 'hand' : DISPLAY.test(family) ? 'display' : SERIF.test(family) && !/sans/i.test(family) ? 'serif' : 'sans'

const darkness = (hex: string | null, page: readonly number[]) => (hex ? Math.min(1, Math.hypot(...toOklab(toRgb(fromHex(hex)!)).map((v, i) => v - page[i]!)) * 1.6) : 0.5)

export function shapeOf(facts: Facts, counts: Counts, palette: readonly Patch[], screen: number): Shape {
  const page = toOklab(toRgb(fromHex(facts.page)!)), map = new Array<number>(COLUMNS * ROWS).fill(0)
  const cell = { w: facts.width / COLUMNS, h: screen / ROWS }
  const lay = (box: { x: number; y: number; w: number; h: number }, weight: number) => {
    for (let r = Math.max(0, Math.floor(box.y / cell.h)); r < Math.min(ROWS, Math.ceil((box.y + box.h) / cell.h)); r++) {
      for (let c = Math.max(0, Math.floor(box.x / cell.w)); c < Math.min(COLUMNS, Math.ceil((box.x + box.w) / cell.w)); c++) {
        const wide = Math.min(box.x + box.w, (c + 1) * cell.w) - Math.max(box.x, c * cell.w), high = Math.min(box.y + box.h, (r + 1) * cell.h) - Math.max(box.y, r * cell.h)
        if (wide > 0 && high > 0) map[r * COLUMNS + c] = Math.min(1, map[r * COLUMNS + c]! + (wide * high * weight) / (cell.w * cell.h))
      }
    }
  }
  for (const b of facts.boxes) if (b.fill && b.fill !== b.on) lay(b, darkness(b.fill, page) * 0.6)
  // Letters cover about a third of the box of their line.
  const inked = (l: Line) => 0.34 * (0.6 + l.weight / 1000)
  for (const l of facts.lines) lay(l, darkness(l.colour, page) * inked(l))
  const largest = facts.lines.reduce<Line | undefined>((a, l) => (!a || l.size > a.size ? l : a), undefined)
  const blocks = facts.blocks.filter(b => b.rows.length > 0), chars = facts.lines.reduce((n, l) => n + l.chars, 0)
  const frames = facts.boxes.filter(isFrame)
  return {
    palette: palette.slice(0, 10).map(({ colour, share }) => [...toOklab(toRgb(colour)), share] as const),
    map: map.map(v => Math.round(v * 1000) / 1000),
    title: counts.body ? counts.title / counts.body : 1,
    heavy: largest ? largest.weight / 900 : 0,
    form: formOf(largest?.family ?? ''),
    centred: blocks.length ? blocks.filter(b => b.align === 'center').length / blocks.length : 0,
    boxed: Math.min(1, frames.length / 12),
    round: Math.min(1, counts.radius / 24),
    dense: Math.min(1, (chars / (facts.width * facts.height)) * 1400),
  }
}

/** The least work that turns the areas of one palette into those of the other. */
function moved(one: Shape['palette'], other: Shape['palette']): number {
  const left = one.map(p => p[3]), right = other.map(p => p[3])
  const pairs = one.flatMap((a, i) => other.map((b, k) => ({ i, k, off: Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]) }))).sort((a, b) => a.off - b.off)
  let work = 0, done = 0
  for (const { i, k, off } of pairs) {
    const share = Math.min(left[i]!, right[k]!)
    if (share <= 0) continue
    left[i]! -= share; right[k]! -= share; work += share * off; done += share
  }
  // Two colours half the lightness scale apart are as unlike as black and white here.
  const FAR = 0.5
  return done ? Math.min(1, work / done / FAR) : 1
}

export interface Unlike { readonly all: number; readonly colour: number; readonly layout: number; readonly type: number; readonly dress: number }

/** From 0, the same at a glance, to 1. */
export function unlike(a: Shape, b: Shape): Unlike {
  const near = (x: number, y: number) => Math.abs(x - y)
  const colour = moved(a.palette, b.palette)
  const layout = Math.min(1, (a.map.reduce((n, v, i) => n + near(v, b.map[i]!), 0) / a.map.length) * 3)
  const type = Math.min(1, Math.abs(Math.log2(a.title / b.title)) * 0.35 + near(a.heavy, b.heavy) * 0.5 + (a.form === b.form ? 0 : 0.35))
  const dress = Math.min(1, (near(a.centred, b.centred) + near(a.boxed, b.boxed) + near(a.round, b.round) + near(a.dense, b.dense)) / 2)
  return { all: 0.35 * colour + 0.3 * layout + 0.2 * type + 0.15 * dress, colour, layout, type, dress }
}
