/** The flows' sixteen lights, and the heat of a gauge. */

import type { Flame } from '../candle'
import { FLOW_TINTS } from '../scene'

type Channels = readonly [r: number, g: number, b: number]

const clamp = (value: number) => Math.min(1, Math.max(0, value))
const mix = (a: number, b: number, t: number) => a + (b - a) * t

function toLinear(l: number, c: number, h: number): Channels {
  const a = c * Math.cos(h * Math.PI / 180), b = c * Math.sin(h * Math.PI / 180)
  const L = (l + 0.3963377774 * a + 0.2158037573 * b) ** 3, M = (l - 0.1055613458 * a - 0.0638541728 * b) ** 3, S = (l - 0.0894841775 * a - 1.291485548 * b) ** 3
  return [
    4.0767416621 * L - 3.3077115913 * M + 0.2309699292 * S,
    -1.2684380046 * L + 2.6097574011 * M - 0.3413193965 * S,
    -0.0041960863 * L - 0.7034186147 * M + 1.707614701 * S,
  ]
}
const shown = (channels: Channels) => channels.every((v) => v >= -0.0005 && v <= 1.0005)

/** A colour the screen cannot show loses strength until it can. Cut off instead, it would change its hue. */
function rgbOf(l: number, c: number, h: number): Channels {
  let strength = c
  if (!shown(toLinear(l, c, h))) {
    let low = 0, high = c
    for (let i = 0; i < 14; i++) { const middle = (low + high) / 2; if (shown(toLinear(l, middle, h))) low = middle; else high = middle }
    strength = low
  }
  const byte = (v: number) => Math.round(255 * (v <= 0.0031308 ? 12.92 * Math.max(0, v) : 1.055 * Math.min(1, v) ** (1 / 2.4) - 0.055))
  const [r, g, b] = toLinear(l, strength, h)
  return [byte(r), byte(g), byte(b)]
}

export const cssOf = ([r, g, b]: Channels, alpha = 1): string => alpha >= 1 ? `rgb(${r},${g},${b})` : `rgba(${r},${g},${b},${Math.max(0, alpha).toFixed(3)})`

/** The hues at the foot, in the body and on the ridge of a hill of light. `strength` is less than 1 for a pale one. */
interface Tint { readonly hues: Channels; readonly strength: number }
const tint = (foot: number, body: number, ridge: number, strength = 1): Tint => ({ hues: [foot, body, ridge], strength })

/** Red stays free: on a gauge it means too much. Neighbours in this list are far apart. */
const TINTS: readonly Tint[] = [
  tint(336, 356, 14), tint(284, 304, 322), tint(70, 92, 100, 0.42), tint(268, 238, 214),
  tint(132, 120, 112), tint(230, 206, 192), tint(44, 74, 86), tint(156, 141, 128),
  tint(262, 246, 230, 0.4), tint(312, 330, 346), tint(178, 160, 146), tint(12, 44, 66),
  tint(258, 278, 294), tint(202, 184, 172), tint(16, 36, 54, 0.45), tint(74, 98, 106),
]

const turned = (from: number, to: number, t: number) => from + (((to - from + 540) % 360) - 180) * t

function rampAt({ hues: [foot, body, ridge], strength }: Tint, t: number): Channels {
  // Yellow as light as the others is olive.
  const lift = 0.085 * Math.exp(-(((body - 100) / 30) ** 2)) * t + (strength < 1 ? 0.05 * t : 0)
  const chroma = t < 0.7 ? mix(0.09, 0.195, t / 0.7) : mix(0.195, 0.15, (t - 0.7) / 0.3)
  return rgbOf(mix(0.27, 0.87, t) + lift, chroma * strength, t < 0.6 ? turned(foot, body, t / 0.6) : turned(body, ridge, (t - 0.6) / 0.4))
}

const STEPS = 64
const ramps = new Map<number, readonly Channels[]>()

/** The light of a flow, from its dark foot (0) to its ridge (1). */
export function light(flowTint: number, t: number): Channels {
  let ramp = ramps.get(flowTint)
  if (ramp === undefined) {
    const found = TINTS[flowTint]
    if (found === undefined) throw new RangeError(`tint ${flowTint} of ${FLOW_TINTS}`)
    ramp = Array.from({ length: STEPS + 1 }, (_, i) => rampAt(found, i / STEPS))
    ramps.set(flowTint, ramp)
  }
  return ramp[Math.round(clamp(t) * STEPS)] ?? [0, 0, 0]
}
export const shade = (flowTint: number, t: number, alpha = 1): string => cssOf(light(flowTint, t), alpha)

/** From cool to hot, as btop paints the load of a processor: share, lightness, chroma, hue. */
const HEAT = [[0, 0.7, 0.125, 172], [0.22, 0.8, 0.165, 142], [0.42, 0.86, 0.17, 104], [0.62, 0.8, 0.165, 70], [0.8, 0.71, 0.19, 44], [1, 0.65, 0.235, 27]] as const

export function heat(share: number, quiet = false): string {
  const t = clamp(share), at = Math.max(1, HEAT.findIndex(([edge]) => t <= edge)), a = HEAT[at - 1] ?? HEAT[0], b = HEAT[at] ?? HEAT[5]
  const u = (t - a[0]) / (b[0] - a[0])
  // A cool number stays low. Only a hot one glows.
  const k = quiet ? clamp(t / 0.6) : 1
  return cssOf(rgbOf(mix(a[1], b[1], u) * mix(0.86, 1, k), mix(a[2], b[2], u) * mix(0.62, 1, k), mix(a[3], b[3], u)))
}
export const HEAT_BAR = `linear-gradient(90deg, ${Array.from({ length: 13 }, (_, i) => heat(i / 12)).join(',')})`

/** The light a Keeper's own flame throws on it. */
export const FLAMES: { readonly [K in Flame]: Channels } = {
  ember: [255, 122, 62], azure: [96, 164, 255], jade: [92, 224, 150], violet: [182, 124, 255], pink: [255, 122, 178], gold: [255, 188, 84],
}
