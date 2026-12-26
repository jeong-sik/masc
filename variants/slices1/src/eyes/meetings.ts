// Where the letters of each line lie, and which run into those of another.
// Boxes say little here: a line of small letters can stand inside the box of a
// tall one. So the lines are set again on a canvas. Runs inside the page.
import type { Line, Point, Setting, Words } from './words.ts'

/** Letters of two lines that run into each other. */
export interface Meeting {
  /** Places in the list of lines. The upper one begins higher. */
  readonly upper: number
  readonly lower: number
  /** How far the lower one would have to go down to clear the upper one, in px. */
  readonly deep: number
  /** How much of the letters of the smaller one lies on the other, from 0 to 1. */
  readonly part: number
  /** Points that belong to the letters of one alone, to see whether both show. */
  readonly ofUpper: readonly Point[]
  readonly ofLower: readonly Point[]
}

export function readMeetings({ lines, settings, windows }: Words): { points: { points: Point[]; blanks: Point[] }[]; meetings: Meeting[] } {
  // The strokes of small letters are thinner than a pixel, so they are set larger.
  const MOST_PIXELS = 250_000, FINE = 28, INKED = 128, CLEAR = 0.03, MOST_POINTS = 24
  // One letter has few strokes, which can slip between those of the word it lies on.
  const SPREAD = 0.08
  const sheet = document.createElement('canvas').getContext('2d', { willReadFrequently: true })!
  const setAgain = ({ words, font, spacing, gap, place }: Setting, area: Line['ink'], scale: number, spread = 0): Uint8Array => {
    sheet.canvas.width = Math.ceil(area.w * scale); sheet.canvas.height = Math.ceil(area.h * scale)
    sheet.setTransform(scale, 0, 0, scale, -area.x * scale, -area.y * scale)
    sheet.transform(...place)
    sheet.font = font; sheet.letterSpacing = spacing; sheet.wordSpacing = gap
    sheet.fillText(words, 0, 0)
    if (spread) { sheet.lineWidth = (spread * 2) / Math.hypot(place[2], place[3]); sheet.strokeText(words, 0, 0) }
    const { data } = sheet.getImageData(0, 0, sheet.canvas.width, sheet.canvas.height), inked = new Uint8Array(data.length / 4)
    for (let i = 0; i < inked.length; i++) if (data[i * 4 + 3]! > INKED) inked[i] = 1
    return inked
  }
  const scaleOf = ({ w, h }: Line['ink'], size: number) => Math.min(Math.max(1, FINE / size), Math.sqrt(MOST_PIXELS / (w * h)))
  /** Some of the points where `is` holds, spread evenly. */
  const pointsIn = (all: Uint8Array, is: (i: number) => boolean, area: Line['ink'], scale: number): Point[] => {
    const wide = Math.ceil(area.w * scale), found: number[] = []
    for (let i = 0; i < all.length; i++) if (is(i)) found.push(i)
    const step = Math.max(1, Math.floor(found.length / MOST_POINTS))
    return found.filter((_, k) => k % step === 0).map(i => [Math.round(area.x + ((i % wide) + 0.5) / scale), Math.round(area.y + (Math.floor(i / wide) + 0.5) / scale)])
  }

  // A blank keeps clear of any letter by this many px, half a pixel of the picture being blur, and stands
  // near one, in em: letters of another shape would lie there.
  const CLEAR_OF = 3, NEAR = 0.08
  const points = lines.map(({ ink, size, within }, i) => {
    const setting = settings[i], open = windows[i]!
    if (!setting || !within || ink.w < 1 || ink.h < 1) return { points: [], blanks: [] }
    const scale = scaleOf(ink, size), shows = ([x, y]: Point) => x >= open.left && x < open.right && y >= open.top && y < open.bottom
    const letters = setAgain(setting, ink, scale), close = setAgain(setting, ink, scale, CLEAR_OF), wide = setAgain(setting, ink, scale, CLEAR_OF + 1 + size * NEAR)
    return { points: pointsIn(letters, k => !!letters[k], ink, scale).filter(shows), blanks: pointsIn(close, k => !close[k] && !!wide[k], ink, scale).filter(shows) }
  })

  const meetings: Meeting[] = []
  const meet = (upper: number, lower: number) => {
    const a = lines[upper]!, b = lines[lower]!, one = settings[upper], other = settings[lower]
    const x = Math.max(a.ink.x, b.ink.x), right = Math.min(a.ink.x + a.ink.w, b.ink.x + b.ink.w)
    const y = Math.min(a.ink.y, b.ink.y), bottom = Math.max(a.ink.y + a.ink.h, b.ink.y + b.ink.h)
    if (!one || !other || right - x < 1) return
    const small = Math.min(a.size, b.size), area = { x, y, w: right - x, h: bottom - y }, scale = scaleOf(area, small)
    const first = setAgain(one, area, scale), second = setAgain(other, area, scale)
    const near = a.chars === 1 || b.chars === 1 ? setAgain(b.chars === 1 ? other : one, area, scale, small * SPREAD) : undefined
    const w = Math.ceil(area.w * scale), h = Math.ceil(area.h * scale), clear = small * CLEAR * scale
    let deep = 0, shared = 0, ofFirst = 0, ofSecond = 0
    for (let c = 0; c < w; c++) {
      let low = -1, high = -1
      for (let r = 0; r < h; r++) {
        const i = r * w + c
        if (first[i]) { low = r; ofFirst++ }
        if (second[i]) { ofSecond++; if (high < 0) high = r }
        if (near ? near[i] && (b.chars === 1 ? first[i] : second[i]) : first[i] && second[i]) shared++
      }
      if (low >= 0 && high >= 0) deep = Math.max(deep, low - high + 1 + clear)
    }
    if (!shared) return
    meetings.push({
      upper, lower, deep: Math.round((deep / scale) * 10) / 10, part: Math.min(1, Math.round((shared / Math.max(1, Math.min(ofFirst, ofSecond))) * 1000) / 1000),
      ofUpper: pointsIn(first, i => !!first[i] && !second[i], area, scale), ofLower: pointsIn(second, i => !!second[i] && !first[i], area, scale),
    })
  }
  const down = lines.map((_, i) => i).sort((p, q) => lines[p]!.ink.y - lines[q]!.ink.y)
  down.forEach((upper, i) => {
    const a = lines[upper]!.ink
    for (let k = i + 1; k < down.length; k++) {
      const b = lines[down[k]!]!.ink
      if (b.y >= a.y + a.h) break
      if (b.x < a.x + a.w && a.x < b.x + b.w) meet(upper, down[k]!)
    }
  })
  return { points, meetings }
}
