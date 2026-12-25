/** The sky over the skyline: the questions that wait for a person, and what is true of the whole workspace now. */

import { fitLines, type Measure } from '../kit/words'
import type { StageSize } from '../look'
import { DAY_SLOTS, type LanesScene, type SceneAsk } from '../scene'
import type { Rect } from './flow-rows'
import { koreanFont } from './type'

export interface AskPlace extends Rect {
  readonly ask: SceneAsk
  /** Only its face. The first two are open. */
  readonly folded: boolean
  readonly face: number
  readonly size: number
  readonly lines: readonly string[]
}

export interface Head {
  readonly asks: readonly AskPlace[]
  /** The numbers at the right: they never come lower than this. */
  readonly numbers: { readonly x: number; readonly bottom: number; readonly small: boolean }
  /** Where the dots of the skyline stand. */
  readonly floor: number
  readonly skyline: { readonly x: number; readonly pitch: number; readonly columns: number; readonly dot: number; readonly room: readonly number[] } | null
}

const OPEN = 2
const ASK_GAP = 40
const ASK_FACE_GAP = 16
const textOf = (ask: SceneAsk) => ask.text.replaceAll(/\s+/g, ' ').trim()
/** The axis with its hours. */
export const AXIS = 24

export function headOf(scene: LanesScene, size: Pick<StageSize, 'width' | 'height'>, side: number, measure: Measure): Head {
  const { width, height } = size, asks = scene.asks ?? [], small = width < 1500
  const numbersW = small ? 372 : 506, open = asks.slice(0, OPEN), folded = asks.slice(OPEN)
  const face = height >= 900 ? 104 : height >= 780 ? 92 : 80, letter = height >= 900 ? 20 : height >= 780 ? 19 : 17, top = height >= 900 ? 18 : 14
  const more = 46, step = Math.min(34, 150 / Math.max(1, folded.length)), pile = folded.length === 0 ? 0 : more + step * (folded.length - 1) + 24
  // A short question takes what it needs, and leaves the rest to a long one.
  const room = width - 2 * side - numbersW - pile - (ASK_GAP + face + ASK_FACE_GAP) * open.length
  const wants = open.map((ask) => { const line = measure(textOf(ask), koreanFont(letter)); return Math.min(room, Math.max(200, line <= 430 ? line + 6 : Math.min(760, line * 0.55 + 40))) })
  const given = wants.map(() => 0)
  let left = room
  for (const [n, i] of wants.map((_, at) => at).sort((a, b) => (wants[a] ?? 0) - (wants[b] ?? 0)).entries()) { given[i] = Math.floor(Math.min(wants[i] ?? 0, left / (wants.length - n))); left -= given[i] ?? 0 }
  let x = side
  const places = open.map((ask, i): AskPlace => {
    const words = given[i] ?? 0, { size: fits, lines } = fitLines(textOf(ask), words, { from: letter, to: 15 }, 2, koreanFont, measure)
    const place = { ask, folded: false, face, size: fits, lines, x, y: top, w: face + ASK_FACE_GAP + words, h: face + 8 }
    x += place.w + ASK_GAP
    return place
  })
  const piled = folded.map((ask, i): AskPlace => ({ ask, folded: true, face: more, size: 12, lines: [], x: x + i * step, y: top + 4, w: i === folded.length - 1 ? more : step, h: more }))

  const counted = (scene.flows ?? []).some((f) => f.day?.some((n) => n !== null)), silent = (scene.flows ?? []).every((f) => f.delivered === 0)
  const askBottom = open.length > 0 ? top + face + 10 : 62, bottom = small ? 60 : 68
  const sky = !counted ? 0 : silent ? 16 : height >= 900 ? 118 : height >= 780 ? 92 : 76
  const floor = Math.round(askBottom + sky)
  if (!counted) return { asks: [...places, ...piled], numbers: { x: width - side - numbersW, bottom, small }, floor: floor - AXIS + 12, skyline: null }
  const pitch = (width - 2 * side) / DAY_SLOTS, dot = width >= 2100 ? 4 : 3, columns = Math.floor((pitch + 1) / dot)
  // A half hour under the words stays under them. Where the sky is free it may rise.
  const things = [...[...places, ...piled].map((p) => ({ from: p.x - 6, to: p.x + p.w + 6, bottom: p.folded ? p.y + p.h + 10 : askBottom })), { from: width - side - numbersW, to: width, bottom: bottom + 8 }]
  const slots = Array.from({ length: DAY_SLOTS }, (_, slot) => {
    const from = side + slot * pitch, ceiling = Math.max(22, ...things.filter((t) => t.from < from + pitch && t.to > from).map((t) => t.bottom))
    return Math.max(4, Math.floor((floor - ceiling) / dot))
  })
  return { asks: [...places, ...piled], numbers: { x: width - side - numbersW, bottom, small }, floor, skyline: { x: side, pitch, columns, dot, room: slots } }
}
