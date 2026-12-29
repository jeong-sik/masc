// Where the letters of each line lie, and which run into those of another.
// Boxes say little here: a line of small letters can stand inside the box of a
// tall one. So the lines are set again on a canvas. Runs inside the page.
import type { Rect } from './inside.ts'
import type { Setting } from './setting.ts'
import type { Again, Line, Point, Words } from './words.ts'

/** Letters of two lines that run into each other. */
export interface Meeting {
  /** Places in the list of lines. The upper one begins higher. */
  readonly upper: number
  readonly lower: number
  /** How far the lower one would have to go down to clear the upper one, in px. */
  readonly deep: number
  /** How much of the letters of the smaller one lies on the other, from 0 to 1. */
  readonly part: number
  /** Points of the place that belong to the letters of one alone, to see whether both show there. */
  readonly ofUpper: readonly Point[]
  readonly ofLower: readonly Point[]
}

export function readMeetings({ lines, settings, windows }: Words): { again: Pick<Line, Again>[]; meetings: Meeting[] } {
  // The strokes of small letters are thinner than a pixel, so they are set larger.
  const MOST_PIXELS = 250_000, FINE = 28, INKED = 128, SOME = 24, PER_LETTER = 6
  // One letter has few strokes, which can slip between those of the word it lies on.
  const SPREAD = 0.08
  // Letters that fill their lines touch when the lines are stacked. Both of these are in em of the smaller one.
  const TOUCH = 0.05, CLEAR = 0.03
  const AROUND = 2        // In px, one pixel of the picture. Farther from the place where they meet, a box can end that hides one of the lines.
  /**
   * The letters of a line as far as its window shows them, once for each of these: with so many px around each. They are set
   * on one sheet, one below the other, since most of the time goes with making a sheet and reading it.
   */
  const setAgain = ({ sheet, words, font, spacing, gap, direction, place }: Setting, { left, top, right, bottom }: Rect, area: Line['ink'], scale: number, spreads: readonly number[] = [0]): Uint8Array[] => {
    const wide = Math.ceil(area.w * scale), high = Math.ceil(area.h * scale)
    sheet.canvas.width = wide; sheet.canvas.height = high * spreads.length
    const x = Math.max(left, area.x), y = Math.max(top, area.y)
    for (const [i, spread] of spreads.entries()) {
      sheet.save()
      sheet.setTransform(scale, 0, 0, scale, -area.x * scale, -area.y * scale + i * high)
      sheet.beginPath(); sheet.rect(x, y, Math.max(0, Math.min(right, area.x + area.w) - x), Math.max(0, Math.min(bottom, area.y + area.h) - y)); sheet.clip()
      sheet.transform(...place)
      sheet.font = font; sheet.letterSpacing = spacing; sheet.wordSpacing = gap; sheet.direction = direction; sheet.textAlign = 'left'
      sheet.fillText(words, 0, 0)
      // A line more than twice as wide as a round dot, such as those in "11:17", leaves a ring around it free. One of half that width fills it.
      for (const by of spread ? [spread, spread / 2] : []) { sheet.lineWidth = (by * 2) / Math.hypot(place[2], place[3]); sheet.strokeText(words, 0, 0) }
      sheet.restore()
    }
    const { data } = sheet.getImageData(0, 0, wide, high * spreads.length), size = wide * high
    return spreads.map((_, k) => {
      const inked = new Uint8Array(size)
      for (let i = 0, at = k * size * 4 + 3; i < size; i++, at += 4) if (data[at]! > INKED) inked[i] = 1
      return inked
    })
  }
  const scaleOf = ({ w, h }: Line['ink'], size: number) => Math.min(Math.max(1, FINE / size), Math.sqrt(MOST_PIXELS / (w * h)))
  /** Some of the places where `is` holds, spread evenly. */
  const some = (all: Uint8Array, is: (i: number) => boolean, most = SOME): number[] => {
    const found: number[] = []
    for (let i = 0; i < all.length; i++) if (is(i)) found.push(i)
    const step = Math.max(1, Math.floor(found.length / most))
    return found.filter((_, k) => k % step === 0)
  }
  const pointOf = (area: Line['ink'], scale: number) => (i: number): Point => {
    const wide = Math.ceil(area.w * scale)
    return [Math.round(area.x + ((i % wide) + 0.5) / scale), Math.round(area.y + (Math.floor(i / wide) + 0.5) / scale)]
  }
  const cross = (a: Line['ink'], b: Line['ink']) => a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h

  // A blank keeps clear of any letter by this many px, half a pixel of the picture being blur, and stands
  // near one, in em: letters of another shape would lie there.
  const CLEAR_OF = 3, NEAR = 0.08
  const unset = lines.filter((_, i) => !settings[i])
  const again = lines.map(({ view, size, chars }, i) => {
    const setting = settings[i], open = windows[i]!
    if (!setting || view.w < 1 || view.h < 1) return { points: [], mixed: [], blanks: [], area: 0, crossed: false }
    const scale = scaleOf(view, size), [letters, close, wide] = setAgain(setting, open, view, scale, [0, CLEAR_OF, CLEAR_OF + 1 + size * NEAR]) as [Uint8Array, Uint8Array, Uint8Array]
    // Letters of other lines that stand here, each with the blur around it.
    const others = settings.flatMap((its, k) => (its && k !== i && cross(view, lines[k]!.ink) ? setAgain(its, windows[k]!, view, scale, [CLEAR_OF]) : []))
    const alone = (k: number) => others.every(o => !o[k]), at = pointOf(view, scale)
    const all = some(letters, k => !!letters[k], Math.max(SOME, chars * PER_LETTER))
    return {
      points: all.filter(alone).map(at), mixed: all.filter(k => !alone(k)).map(at),
      area: letters.reduce((n, is) => n + is, 0) / scale ** 2, crossed: unset.some(l => cross(view, l.ink)),
      blanks: some(close, k => !close[k] && !!wide[k] && alone(k)).map(at),
    }
  })

  const meetings: Meeting[] = []
  const meet = (upper: number, lower: number) => {
    const a = lines[upper]!, b = lines[lower]!, one = settings[upper], other = settings[lower]
    const x = Math.max(a.ink.x, b.ink.x), right = Math.min(a.ink.x + a.ink.w, b.ink.x + b.ink.w)
    const y = Math.min(a.ink.y, b.ink.y), bottom = Math.max(a.ink.y + a.ink.h, b.ink.y + b.ink.h)
    if (!one || !other || right - x < 1) return
    const small = Math.min(a.size, b.size), area = { x, y, w: right - x, h: bottom - y }, scale = scaleOf(area, small)
    const [first] = setAgain(one, windows[upper]!, area, scale) as [Uint8Array], [second] = setAgain(other, windows[lower]!, area, scale) as [Uint8Array]
    const near = a.chars === 1 || b.chars === 1 ? setAgain(b.chars === 1 ? other : one, windows[b.chars === 1 ? lower : upper]!, area, scale, [small * SPREAD])[0] : undefined
    const w = Math.ceil(area.w * scale), h = Math.ceil(area.h * scale)
    let deep = 0, shared = 0, ofFirst = 0, ofSecond = 0
    const place = { left: w, top: h, right: 0, bottom: 0 }
    for (let c = 0; c < w; c++) {
      let low = -1, high = -1
      for (let r = 0; r < h; r++) {
        const i = r * w + c
        if (first[i]) { low = r; ofFirst++ }
        if (second[i]) { ofSecond++; if (high < 0) high = r }
        if (!(near ? near[i] && (b.chars === 1 ? first[i] : second[i]) : first[i] && second[i])) continue
        shared++
        place.left = Math.min(place.left, c); place.right = Math.max(place.right, c); place.top = Math.min(place.top, r); place.bottom = Math.max(place.bottom, r)
      }
      if (low >= 0 && high >= 0) deep = Math.max(deep, low - high + 1)
    }
    if (!shared || deep <= small * TOUCH * scale) return
    /** Points of the letters of one alone: in the place where they meet, or around it too where few are in there. */
    const alone = (own: Uint8Array, other: Uint8Array): Point[] => {
      const within = (by: number) => some(own, i => {
        const c = i % w, r = Math.floor(i / w)
        return !!own[i] && !other[i] && c >= place.left - by && c <= place.right + by && r >= place.top - by && r <= place.bottom + by
      })
      const here = within(0)
      return (here.length * 2 < SOME ? within(AROUND * scale) : here).map(pointOf(area, scale))
    }
    const part = Math.min(1, shared / Math.max(1, Math.min(ofFirst, ofSecond)))
    meetings.push({ upper, lower, deep: Math.round((deep / scale + small * CLEAR) * 10) / 10, part, ofUpper: alone(first, second), ofLower: alone(second, first) })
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
  return { again, meetings }
}
