// Colour as OKLCH, with sRGB as the edge of what a screen shows.

export interface Colour { readonly l: number; readonly c: number; readonly h: number; readonly a: number }
export type Rgb = readonly [number, number, number]
/** A colour in hexadecimal digits, as `fromHex` reads it. */
export type Hex = `#${string}`

const TURN = 360
const DIGITS = 4
/** A number as CSS gets it, without the noise of arithmetic. */
export const fine = (n: number): number => Number(n.toFixed(DIGITS))
const clamp = (n: number, low: number, high: number) => Math.min(high, Math.max(low, n))
/** Linearizes an sRGB channel in [0, 1] per IEC 61966-2-1 / WCAG 2.2. */
export const toLinear = (v: number): number => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)
const toGamma = (v: number) => (v <= 0.0031308 ? v * 12.92 : 1.055 * v ** (1 / 2.4) - 0.055)

// The matrices are those of CSS Color 4 for OKLab and linear sRGB.
export function toOklab([red, green, blue]: Rgb): readonly [number, number, number] {
  const r = toLinear(red), g = toLinear(green), b = toLinear(blue)
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
  return [
    0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  ]
}

function toLinearRgb(l: number, a: number, b: number): readonly [number, number, number] {
  const x = (l + 0.3963377774 * a + 0.2158037573 * b) ** 3
  const y = (l - 0.1055613458 * a - 0.0638541728 * b) ** 3
  const z = (l - 0.0894841775 * a - 1.291485548 * b) ** 3
  return [
    4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z,
    -1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z,
    -0.0041960863 * x - 0.7034186147 * y + 1.707614701 * z,
  ]
}

export function fromRgb(rgb: Rgb, a = 1): Colour {
  const [l, x, y] = toOklab(rgb)
  const c = Math.hypot(x, y)
  // A grey has no hue; rounding noise must not give it one.
  return { l, c: c < 1e-4 ? 0 : c, h: c < 1e-4 ? 0 : ((Math.atan2(y, x) * 180) / Math.PI + TURN) % TURN, a }
}

const GAMUT_SLACK = 1e-4
const inGamut = (rgb: readonly number[]) => rgb.every(v => v >= -GAMUT_SLACK && v <= 1 + GAMUT_SLACK)

const linearOf = ({ l, h }: Colour, c: number) => { const angle = (h * Math.PI) / 180; return toLinearRgb(l, c * Math.cos(angle), c * Math.sin(angle)) }

/** The colour with as much of its chroma as sRGB has room for. Lightness and hue stay. */
export function fitted(colour: Colour): Colour {
  if (inGamut(linearOf(colour, colour.c))) return colour
  let low = 0, high = colour.c
  const STEPS = 24
  for (let i = 0; i < STEPS; i++) { const middle = (low + high) / 2; if (inGamut(linearOf(colour, middle))) low = middle; else high = middle }
  return { ...colour, c: low }
}

/** The colour as a browser shows it on a screen of sRGB: where there is no room for it, each channel stops at its own end. */
export function cut(colour: Colour): Colour {
  const [r, g, b] = linearOf(colour, colour.c), shown = (v: number) => toGamma(clamp(v, 0, 1))
  return inGamut([r, g, b]) ? colour : fromRgb([shown(r), shown(g), shown(b)], colour.a)
}

export function toRgb(colour: Colour): Rgb {
  const [r, g, b] = linearOf(colour, fitted(colour).c)
  return [toGamma(clamp(r, 0, 1)), toGamma(clamp(g, 0, 1)), toGamma(clamp(b, 0, 1))]
}

const byte = (v: number) => Math.round(clamp(v, 0, 1) * 255).toString(16).padStart(2, '0')

export function toHex(colour: Colour): string {
  const body = `#${toRgb(colour).map(byte).join('')}`
  return colour.a < 1 ? body + byte(colour.a) : body
}

export function fromHex(text: string): Colour | undefined {
  const digits = /^#([0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$/i.exec(text)?.[1]
  if (!digits) return undefined
  const wide = digits.length <= 4 ? [...digits].map(d => d + d).join('') : digits
  const at = (i: number) => parseInt(wide.slice(i * 2, i * 2 + 2), 16) / 255
  return fromRgb([at(0), at(1), at(2)], wide.length === 8 ? at(3) : 1)
}

/** Between two colours in OKLab, where equal steps look equal. */
export function mix(one: Colour, other: Colour, share: number): Colour {
  const flat = ({ l, c, h, a }: Colour) => [l, c * Math.cos((h * Math.PI) / 180), c * Math.sin((h * Math.PI) / 180), a] as const
  const from = flat(one), to = flat(other)
  const [l, x, y, a] = [0, 1, 2, 3].map(i => from[i]! * (1 - share) + to[i]! * share) as [number, number, number, number]
  const c = Math.hypot(x, y)
  return { l, c: c < 1e-4 ? 0 : c, h: c < 1e-4 ? 0 : ((Math.atan2(y, x) * 180) / Math.PI + TURN) % TURN, a }
}

export const luminance = (rgb: Rgb): number => 0.2126 * toLinear(rgb[0]) + 0.7152 * toLinear(rgb[1]) + 0.0722 * toLinear(rgb[2])

/** The colour as a screen shows it: from the digits that CSS gets, and in 8 bits. What it lets through is its ground. */
function seen({ l, c, h, a }: Colour, ground?: Colour): Rgb {
  const [r, g, b] = toRgb({ l: fine(l), c: fine(c), h: fine(h), a }), under = ground && seen(ground)
  const step = (own: number, below = own) => Math.round((own * a + below * (1 - a)) * 255) / 255
  return [step(r, under?.[0]), step(g, under?.[1]), step(b, under?.[2])]
}

/** The contrast ratio of WCAG 2, from 1 to 21, of a colour on its ground. The ground is one that lets nothing through. */
export function contrast(colour: Colour, ground: Colour): number {
  const [low, high] = [luminance(seen(colour, ground)), luminance(seen(ground))].sort((a, b) => a - b) as [number, number]
  return (high + 0.05) / (low + 0.05)
}

// A browser reckons with other matrices, and one colour in thirty comes out a
// step of 8 bits away. That takes less than a hundredth and a half of a contrast.
const STEP = 1.015

/**
 * The colour in the nearest lightness that reads on this ground with at least
 * this contrast; its hue stays. Where none does, the lightness that reads best.
 * One that lets too much of the ground through to read becomes solid.
 */
export function clear(colour: Colour, ground: Colour, least: number): Colour {
  if (contrast(colour, ground) >= least) return colour
  const solid = colour.a < 1 ? fromRgb(seen(colour, ground)) : colour
  const at = (l: number) => contrast({ ...solid, l }, ground), wanted = least * STEP
  /** The first lightness from here to the end that reads, or undefined. */
  const towards = (end: 0 | 1): number | undefined => {
    if (at(end) < wanted) return undefined
    let not = solid.l, does: number = end
    const STEPS = 24
    for (let i = 0; i < STEPS; i++) { const middle = (not + does) / 2; if (at(middle) >= wanted) does = middle; else not = middle }
    return does
  }
  const [found] = [towards(0), towards(1)].filter(l => l !== undefined).sort((a, b) => Math.abs(a - solid.l) - Math.abs(b - solid.l))
  return { ...solid, l: found ?? (at(0) > at(1) ? 0 : 1) }
}

/** How far apart two colours look: the distance in OKLab. */
export function distance(one: Rgb, other: Rgb): number {
  const a = toOklab(one), b = toOklab(other)
  return Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2])
}

// -- APCA-W3 0.0.98G-4g perceptual lightness contrast (Lc). --

export const APCA_VERSION = 'APCA-W3 0.0.98G-4g'

const APCA_TRC = 2.4
const APCA_RCO = 0.2126729, APCA_GCO = 0.7151522, APCA_BCO = 0.0721750
const APCA_BLK_THRS = 0.022, APCA_BLK_CLMP = 1.414
const APCA_DELTA_Y_MIN = 0.0005
const APCA_NORM_BG = 0.56, APCA_NORM_TXT = 0.57
const APCA_REV_BG = 0.65, APCA_REV_TXT = 0.62
const APCA_SCALE_BOW = 1.14, APCA_SCALE_WOB = 1.14
const APCA_LO_BOW_OFFSET = 0.027, APCA_LO_WOB_OFFSET = 0.027
const APCA_LO_CLIP = 0.1

const isUnitRgb = (rgb: Rgb): boolean => rgb.every(v => Number.isFinite(v) && v >= 0 && v <= 1)
const apcaSoftClamp = (y: number): number => (y > APCA_BLK_THRS ? y : y + (APCA_BLK_THRS - y) ** APCA_BLK_CLMP)
const apcaLuminance = ([r, g, b]: Rgb): number => APCA_RCO * (r ** APCA_TRC) + APCA_GCO * (g ** APCA_TRC) + APCA_BCO * (b ** APCA_TRC)

/**
 * Pure APCA-W3 0.0.98G-4g perceptual contrast (`Lc` in roughly [-108, +106]).
 * Positive `Lc` indicates dark text on light background (BoW); negative `Lc`
 * indicates light text on dark background (WoB). Returns undefined when either
 * colour is non-finite or outside [0, 1] sRGB.
 */
export function apcaRgb(text: Rgb, background: Rgb): number | undefined {
  if (!isUnitRgb(text) || !isUnitRgb(background)) return undefined
  const txtY = apcaSoftClamp(apcaLuminance(text))
  const bgY = apcaSoftClamp(apcaLuminance(background))
  if (Math.abs(bgY - txtY) < APCA_DELTA_Y_MIN) return 0
  if (bgY > txtY) {
    const sapc = (bgY ** APCA_NORM_BG - txtY ** APCA_NORM_TXT) * APCA_SCALE_BOW
    return (sapc < APCA_LO_CLIP ? 0 : sapc - APCA_LO_BOW_OFFSET) * 100
  }
  const sapc = (bgY ** APCA_REV_BG - txtY ** APCA_REV_TXT) * APCA_SCALE_WOB
  return (sapc > -APCA_LO_CLIP ? 0 : sapc + APCA_LO_WOB_OFFSET) * 100
}

/** APCA-W3 0.0.98G-4g contrast of a Colour on an opaque ground. Returns undefined when unmeasurable. */
export function apca(colour: Colour, ground: Colour): number | undefined {
  if (![colour.l, colour.c, colour.h, colour.a, ground.l, ground.c, ground.h, ground.a].every(Number.isFinite)) return undefined
  return apcaRgb(seen(colour, ground), seen(ground))
}

/** APCA-W3 0.0.98G-4g contrast of two hex colours. Returns undefined when either hex cannot be parsed. */
export function apcaHex(textHex: string, backgroundHex: string): number | undefined {
  const txt = fromHex(textHex), bg = fromHex(backgroundHex)
  if (!txt || !bg) return undefined
  return apca(txt, bg)
}

// -- WCAG 2.3.1 saturated red flash channel metrics. --

/** WCAG 2.2 definition of saturated red: R / (R + G + B) >= 0.8. */
export const RED_SATURATION = 0.8
/** WCAG 2.2 red flash scale factor: (R - G - B) * 320, with threshold > 20. */
export const RED_SCALE = 320
export const RED_DELTA = 20

export interface RedSample {
  /** Clamped non-negative (R - G - B) * 320 in linearized sRGB. */
  readonly value: number
  /** True when R / (R + G + B) >= 0.8 in linearized sRGB. */
  readonly saturated: boolean
}

export function redFlashSample([red, green, blue]: Rgb): RedSample {
  const r = toLinear(red), g = toLinear(green), b = toLinear(blue), sum = r + g + b
  return {
    value: Math.max(0, (r - g - b) * RED_SCALE),
    saturated: sum > 0 && r / sum >= RED_SATURATION,
  }
}
