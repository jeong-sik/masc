/** The dots of the display: ink on yellow, with a few printed colours for the candles. Digits have seven segments. */

import { sheet } from '../kit/sheets'

/** Red, green, blue and how dense. A dot is one of these. */
const COLOURS = {
  off: [0, 0, 0, 0], ghost: [70, 44, 0, 24], mid: [58, 36, 0, 118], ink: [40, 24, 0, 240],
  ivory: [255, 250, 232, 225], peach: [255, 190, 140, 235], mint: [150, 232, 190, 235], lavender: [204, 180, 250, 235],
  sky: [150, 208, 255, 235], butter: [255, 246, 150, 225], rose: [255, 158, 176, 235], charcoal: [92, 74, 62, 240],
  ember: [255, 84, 10, 250], azure: [30, 110, 255, 250], jade: [0, 168, 96, 250], violet: [142, 62, 240, 250], pink: [250, 50, 150, 250], gold: [255, 255, 240, 250],
  crimson: [206, 20, 30, 250], soot: [70, 52, 40, 250], brass: [176, 112, 10, 250], bone: [255, 252, 240, 250], blossom: [255, 120, 170, 250],
  white: [255, 255, 250, 250], blood: [214, 10, 20, 250], leaf: [30, 140, 50, 250], blue: [40, 90, 210, 250], silver: [205, 212, 220, 250], oak: [140, 84, 34, 250],
} as const
export type Colour = keyof typeof COLOURS
const CODES = Object.keys(COLOURS) as readonly Colour[]
const VALUES = new Uint32Array(CODES.map((name) => { const [r, g, b, a] = COLOURS[name]; return (a << 24 | b << 16 | g << 8 | r) >>> 0 }))
const codeOf = new Map(CODES.map((name, i) => [name, i]))

export interface Pressed { readonly on: readonly (readonly [number, number])[]; readonly w: number }
export type FontOf = (size: number) => string

export interface Dots {
  readonly across: number
  readonly down: number
  readonly put: (x: number, y: number, colour?: Colour) => void
  readonly fill: (x: number, y: number, w: number, h: number, colour?: Colour) => void
  /** Writes words with their foot at `y`. Answers how wide they are. */
  readonly say: (text: string, x: number, y: number, size: number, font: FontOf, align?: 'left' | 'right') => number
  /** Writes digits, `-` and `:`. Answers where they end. */
  readonly digits: (text: string, x: number, y: number, w: number, h: number, thick: number) => number
  readonly clear: () => void
  readonly flush: (onto: CanvasRenderingContext2D) => void
}

const page = new OffscreenCanvas(1, 1), pen = page.getContext('2d', { willReadFrequently: true })
const pressed = new Map<string, Pressed>()

/** Words pressed into dots by the fonts of the page. */
export function wordDots(text: string, size: number, font: FontOf): Pressed {
  const css = font(size), key = `${css}|${text}`, known = pressed.get(key)
  if (known !== undefined) return known
  if (pen === null) throw new Error('no 2d context')
  const c = pen
  c.font = css
  const w = Math.max(1, Math.ceil(c.measureText(text).width) + 2), h = Math.ceil(size * 1.35), foot = Math.round(size)
  page.width = w
  page.height = h
  c.font = css
  c.fillText(text, 1, foot)
  const { data } = c.getImageData(0, 0, w, h), on: (readonly [number, number])[] = []
  let right = 0
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) if ((data[(y * w + x) * 4 + 3] ?? 0) > 116) { on.push([x, y - foot]); right = Math.max(right, x) }
  const made = { on, w: right + 1 }
  if (pressed.size > 300) pressed.clear()
  pressed.set(key, made)
  return made
}

const gapOf = (w: number): number => Math.max(2, Math.round(w * 0.22))
const colonOf = (thick: number): number => Math.max(2, thick - 1)

/** How wide digits of this size are. */
export function digitsWide(text: string, w: number, thick: number): number {
  return [...text].reduce((all, letter) => all + (letter === ':' ? colonOf(thick) : w) + gapOf(w), -gapOf(w))
}

const SEGMENTS: Readonly<Record<string, string>> = { 0: 'abcdef', 1: 'bc', 2: 'abged', 3: 'abgcd', 4: 'fgbc', 5: 'afgcd', 6: 'afgedc', 7: 'abc', 8: 'abcdefg', 9: 'abcdfg', '-': 'g' }
const segments = new Map<string, readonly (readonly [string, number, number])[]>()

function segmentDots(w: number, h: number, t: number): readonly (readonly [string, number, number])[] {
  const key = `${w},${h},${t}`, known = segments.get(key)
  if (known !== undefined) return known
  const out: [string, number, number][] = [], m = (h - 1) / 2
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const right = w - 1 - x, low = h - 1 - y, side = Math.min(x, right), from = Math.abs(y - m)
    if (y < t && side > y) out.push(['a', x, y])
    else if (low < t && side > low) out.push(['d', x, y])
    else if (from <= (t - 1) / 2 && side > from + 0.4 && side >= Math.floor(t / 2) - 0.5 + from * 0.6) out.push(['g', x, y])
    else if (side < t) {
      const up = y < m, clear = up ? Math.min(y - side, m - side * 0.55 - y) : Math.min(low - side, y - m - side * 0.55)
      if (clear >= 0.9) out.push([x < right ? (up ? 'f' : 'e') : (up ? 'b' : 'c'), x, y])
    }
  }
  segments.set(key, out)
  return out
}

export function dotsOf(across: number, down: number): Dots {
  const { canvas, context } = sheet(across, down), image = context.createImageData(across, down), cells = new Uint32Array(image.data.buffer)
  const put = (x: number, y: number, colour: Colour = 'ink') => {
    const i = Math.round(x), j = Math.round(y)
    if (i >= 0 && j >= 0 && i < across && j < down) cells[j * across + i] = VALUES[codeOf.get(colour) ?? 0] ?? 0
  }
  return {
    across, down, put,
    fill(x, y, w, h, colour) { for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) put(x + i, y + j, colour) },
    say(text, x, y, size, font, align = 'left') {
      const { on, w } = wordDots(text, size, font), from = align === 'right' ? x - w : x
      for (const [i, j] of on) put(from + i, y + j)
      return w
    },
    digits(text, x, y, w, h, thick) {
      const all = segmentDots(w, h, thick), gap = gapOf(w)
      let at = x
      for (const letter of text) {
        if (letter === ':') { const q = colonOf(thick); for (const v of [0.28, 0.64]) for (let i = 0; i < q * q; i++) put(at + i % q, y + Math.round(h * v) + Math.floor(i / q)); at += q + gap; continue }
        const lit = SEGMENTS[letter] ?? ''
        for (const [name, i, j] of all) put(at + i, y + j, lit.includes(name) ? 'ink' : 'ghost')
        at += w + gap
      }
      return at - gap
    },
    clear() { cells.fill(0) },
    flush(onto) {
      const { width, height } = onto.canvas, one = width / across
      context.putImageData(image, 0, 0)
      onto.clearRect(0, 0, width, height)
      onto.imageSmoothingEnabled = false
      // The dots throw a faint shadow on the back of the glass.
      onto.globalAlpha = 0.18
      onto.drawImage(canvas, one * 0.8, one, width, height)
      onto.globalAlpha = 1
      onto.drawImage(canvas, 0, 0, width, height)
    },
  }
}

export type Pen = (x: number, y: number, colour?: Colour) => void

/** A pen that draws every dot `zoom` times as large, from a corner. */
export function penAt(dots: Dots, x: number, y: number, zoom: number): Pen {
  return (i, j, colour = 'ink') => { dots.fill(x + i * zoom, y + j * zoom, zoom, zoom, colour) }
}
