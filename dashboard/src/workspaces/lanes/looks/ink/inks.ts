/** The mineral colours, and what the same colour is as ink on this paper and as text over it. */

import type { Rgb } from '../kit/colour'
import { clamp, SOOT } from './brush'

/** Handmade paper of the mulberry. The scrolls are of a whiter one. */
export const PAPER: Rgb = [0.906, 0.886, 0.842]

const light = (v: number) => v ** 2.2
const channels = (hex: string): Rgb => { const n = Number.parseInt(hex.slice(1), 16); return [(n >> 16 & 255) / 255, (n >> 8 & 255) / 255, (n & 255) / 255] }
const each = (a: Rgb, make: (v: number, i: 0 | 1 | 2) => number): Rgb => [make(a[0], 0), make(a[1], 1), make(a[2], 2)]

/** The ink that turns this paper into that colour. */
export const inkOf = (hex: string): Rgb => each(channels(hex), (v, i) => Math.max(0, -Math.log(clamp(light(v), 0.004, 1) / light(PAPER[i]))))

/** Cinnabar is kept for what waits for a person and for what was left behind, so no flow has a red like it. */
export const CINNABAR = inkOf('#c62a1a')

/** Ink that is taken away again: white on dark wax, a spark in an eye. */
export const CLEAR: Rgb = [-1, -1, -1]

export type Rock = 'massif' | 'needles' | 'hill' | 'dome'
/** One pigment and one way to paint rock for each colour a flow can have, so that two flows differ in more than colour. */
const FLOWS: readonly (readonly [string, Rock])[] = [
  ['#1560b0', 'massif'], ['#d39a0c', 'hill'], ['#138a55', 'needles'], ['#43389c', 'needles'], ['#8496dc', 'dome'], ['#854a1c', 'hill'], ['#a01f6c', 'dome'], ['#14979a', 'needles'],
  ['#9cac1e', 'hill'], ['#8f48bc', 'massif'], ['#e07426', 'dome'], ['#3ca6dc', 'massif'], ['#4a6420', 'massif'], ['#e07aa8', 'hill'], ['#1c3258', 'dome'], ['#a58a4c', 'needles'],
]
const NO_FLOW: readonly [string, Rock] = ['#7c7a74', 'hill']
const flowAt = (tint: number) => FLOWS[tint] ?? NO_FLOW
export const hexOf = (tint: number): string => flowAt(tint)[0]
export const pigmentOf = (tint: number): Rgb => inkOf(hexOf(tint))
export const rockOf = (tint: number): Rock => flowAt(tint)[1]

/** What presses a seal: vermilion where a person is asked, indigo where a flow is not theirs to change. */
export const VERMILION: Rgb = [0.17, 2.15, 2.35], INDIGO: Rgb = [2.3, 1.55, 0.62]
/** Water that dried up, and what was counted while a flow that is off was still on. */
export const DUST: Rgb = [1.08, 1, 0.92]

/** The colour thick enough to be read: with soot in it. */
export function writingInk(tint: number): Rgb {
  const pigment = pigmentOf(tint), most = Math.max(...pigment)
  return each(pigment, (v, i) => v / most * 0.8 + SOOT[i] * 0.42)
}

/** The same for text on the page. */
export function textColour(tint: number): string {
  const [r, g, b] = each(pigmentOf(tint), (v, i) => clamp((light(PAPER[i]) * Math.exp(-v * 1.3 - SOOT[i] * 0.9)) ** (1 / 2.2)))
  return `rgb(${Math.round(r * 255)} ${Math.round(g * 255)} ${Math.round(b * 255)})`
}
