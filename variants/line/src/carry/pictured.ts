// What of a page of a PDF is a picture, where it can be seen, and how fine it
// is. A browser writes letters as letters and shapes as shapes, and takes a
// picture of whatever the format has no word for, such as a blurred shadow.
// What it writes as a program is as coarse as a viewer makes it, so it is found, too.
import type { Region } from '../eyes/look.ts'
import { type Matrix, matrixOf, SAME, times } from './matrix.ts'
import { isDictionary, type Pdf, readerOf, type Value } from './pdf.ts'

export interface Pictured {
  /** Where it can be seen, in px from the upper left of the page. */
  readonly at: Region
  /** Its own pixels. */
  readonly across: number
  readonly down: number
  /** To an inch of the paper, in the direction that has fewer. One px is the same all along, however far it is drawn out. */
  readonly dots: number
  /** Whether it is shown itself, fills something, tells how much of something is seen, is a letter of a font, such as an emoji, or is a gradient by a program, which has no dots of its own. */
  readonly as: 'itself' | 'ground' | 'mask' | 'letter' | 'program'
  /** Where the PDF has it. */
  readonly picture: Value | undefined
}

/** Whether its pixels are so much like those beside them that nobody sees where one ends, as with a soft light or what is blurred far. It is as good with few of them. */
export function isSmooth({ under, follow, body }: Pdf, picture: Value | undefined): boolean {
  const SEEN = 4, [across = 0, down = 0] = ['/Width', '/Height'].map(name => Number(follow(under(picture, name)))), size = across * down
  const [colours, shown] = [picture, under(picture, '/SMask')].map(one => Buffer.from(body(one), 'latin1')), channels = colours!.length / size
  // Any other is packed in a way that is not read here, or holds more than one of them in a byte.
  if (!(channels === 1 || channels === 3) || (shown!.length > 0 && shown!.length !== size)) return false
  /** How much of a colour is there. What is not seen has no colour of its own. */
  const light = (at: number, channel: number) => (colours![at * channels + channel]! * (shown![at] ?? 255)) / 255
  for (let at = 0; at < size; at++) for (const beside of [at % across ? at - 1 : at, at < across ? at : at - across]) {
    if (Math.abs((shown![at] ?? 0) - (shown![beside] ?? 0)) > SEEN) return false
    for (let channel = 0; channel < channels; channel++) if (Math.abs(light(at, channel) - light(beside, channel)) > SEEN) return false
  }
  return true
}

interface Box { readonly left: number; readonly low: number; readonly right: number; readonly high: number }
/** What a state of the page holds that has to do with pictures. */
interface State { readonly to: Matrix; readonly clip: Box; readonly ground: Value | undefined; readonly font: Value | undefined; readonly size: number }

const INCH = 72, PX = INCH / 96
const NOWHERE: Box = { left: Infinity, low: Infinity, right: -Infinity, high: -Infinity }
const both = (a: Box, b: Box): Box => ({ left: Math.max(a.left, b.left), low: Math.max(a.low, b.low), right: Math.min(a.right, b.right), high: Math.min(a.high, b.high) })
const reach = (box: Box, [a, b, c, d, e, f]: Matrix, x: number, y: number): Box => {
  const across = x * a + y * c + e, up = x * b + y * d + f
  return { left: Math.min(box.left, across), low: Math.min(box.low, up), right: Math.max(box.right, across), high: Math.max(box.high, up) }
}
const UNIT = [[0, 0], [1, 0], [0, 1], [1, 1]] as const
/** So much of its size every letter has, from where it stands to the right and upwards. */
const LETTER = 0.2
/** Two edges that are nearer than this are the same one, told with other digits. */
const THIN = 0.01
const seen = (box: Box) => box.right - box.left > THIN && box.high - box.low > THIN

/** All of them, in the order in which they are drawn. */
export function picturesOn(pdf: Pdf): readonly Pictured[] {
  const found: Pictured[] = [], { under, numbers } = pdf
  const [left = 0, low = 0, right = 0, high = 0] = numbers(under(pdf.page, '/MediaBox')), paper: Box = { left, low, right, high }
  const placeOf = (box: Box): Region => ({ x: (box.left - paper.left) / PX, y: (paper.high - box.high) / PX, width: (box.right - box.left) / PX, height: (box.high - box.low) / PX })

  /** `from` is how the stream lies on the paper. What fills something is seen in all of it, wherever its first tile lies. */
  const walk = (stream: Value | undefined, resources: Value | undefined, from: Matrix, clip: Box, as: Pictured['as'], filled?: Box): void => {
    const words = readerOf(pdf.body(stream)), saved: State[] = []
    let now: State = { to: from, clip, ground: undefined, font: undefined, size: 0 }, line = SAME, path = NOWHERE, clips = false, given: Value[] = []
    const point = (x = 0, y = 0) => { path = reach(path, now.to, x, y) }
    const paint = (box: Box) => {
      const pattern = now.ground
      if (pattern === undefined || !seen(box)) return
      // The other kind is a gradient, which stays one.
      if (pdf.follow(under(pattern, '/Shading', '/ShadingType')) === 1) found.push({ at: placeOf(box), across: 0, down: 0, dots: 0, as: 'program', picture: undefined })
      if (pdf.follow(under(pattern, '/PatternType')) === 1) walk(pattern, under(pattern, '/Resources'), times(matrixOf(numbers(under(pattern, '/Matrix'))), from), box, as === 'mask' ? as : 'ground', box)
    }
    const end = () => { if (clips) now = { ...now, clip: both(now.clip, path) }; clips = false; path = NOWHERE }
    for (let word = words.next(); word !== undefined; word = words.next()) {
      if (typeof word !== 'string' || word === '' || word.startsWith('/')) { given.push(word); continue }
      const n = given.filter(v => typeof v === 'number'), name = String(given.at(-1))
      switch (word) {
        case 'q': saved.push(now); break
        case 'Q': now = saved.pop() ?? now; break
        case 'cm': now = { ...now, to: times(matrixOf(n), now.to) }; break
        case 're': { const [x = 0, y = 0, w = 0, h = 0] = n; for (const [i, j] of UNIT) point(x + i * w, y + j * h); break }
        // A curve stays between its points and those that bend it.
        case 'm': case 'l': case 'c': case 'v': case 'y': for (let i = 0; i < n.length; i += 2) point(n[i], n[i + 1]); break
        case 'W': case 'W*': clips = true; break
        case 'f': case 'F': case 'f*': case 'B': case 'B*': case 'b': case 'b*': case 'S': case 's': paint(both(path, now.clip)); end(); break
        case 'n': end(); break
        case 'BT': line = SAME; break
        case 'Tm': line = matrixOf(n); break
        case 'Td': line = times([1, 0, 0, 1, n[0] ?? 0, n[1] ?? 0], line); break
        case 'Tf': now = { ...now, font: under(resources, '/Font', String(given.at(-2))), size: n.at(-1) ?? 0 }; break
        case 'Tj': case 'TJ': {
          const lies = times([now.size, 0, 0, now.size, 0, 0], times(line, now.to)), drawn = under(now.font, '/Resources'), letters = pdf.follow(under(now.font, '/CharProcs'))
          paint(both(UNIT.reduce((all, [x, y]) => reach(all, lies, x * LETTER, y * LETTER), NOWHERE), now.clip))
          const before = found.length
          if (!isDictionary(letters) || under(drawn, '/XObject') === undefined) break
          // Those of one font are as fine as each other, so the first that is a picture tells of the line.
          const at = times(matrixOf(numbers(under(now.font, '/FontMatrix'))), lies)
          for (const letter of letters.values()) if (found.length === before) walk(letter, drawn, at, now.clip, 'letter')
          break
        }
        case 'cs': case 'rg': case 'g': case 'k': now = { ...now, ground: undefined }; break
        case 'scn': now = { ...now, ground: under(resources, '/Pattern', name) }; break
        case 'gs': {
          const form = under(resources, '/ExtGState', name, '/SMask', '/G')
          if (form !== undefined) walk(form, under(form, '/Resources'), times(matrixOf(numbers(under(form, '/Matrix'))), now.to), now.clip, 'mask')
          break
        }
        case 'Do': {
          const drawn = under(resources, '/XObject', name)
          if (pdf.follow(under(drawn, '/Subtype')) === '/Form') { walk(drawn, under(drawn, '/Resources') ?? resources, times(matrixOf(numbers(under(drawn, '/Matrix'))), now.to), now.clip, as, filled); break }
          const across = Number(pdf.follow(under(drawn, '/Width'))), down = Number(pdf.follow(under(drawn, '/Height'))), [a, b, c, d] = now.to, fine = (px: number, long: number) => (px > 1 ? (INCH * px) / long : Infinity)
          const box = filled ?? both(UNIT.reduce((all, [x, y]) => reach(all, now.to, x, y), NOWHERE), now.clip)
          if (seen(box)) found.push({ at: placeOf(box), across, down, dots: Math.min(fine(across, Math.hypot(a, b)), fine(down, Math.hypot(c, d))), as, picture: drawn })
        }
      }
      given = []
    }
  }
  walk(under(pdf.page, '/Contents'), under(pdf.page, '/Resources'), SAME, paper, 'itself')
  return found
}
