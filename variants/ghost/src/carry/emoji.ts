// The emoji of a PDF, as the page has them. There they are letters of a font
// whose letters are pictures, so they can be selected and found. Skia takes the
// pictures of 64 px, also where the font has finer ones, and on a Mac the
// program that writes the PDF puts them an eighth of their size too high: it
// reads the font by itself (skia::MakeTypefaceWithFontations), and only Core Text
// knows how far they hang down. So the page draws each of them once more, and
// that takes the place of the picture in its letter.
import type { Drawing } from '../eyes/look.ts'
import { type Pixels, readPng } from '../eyes/png.ts'
import { inPdf } from './groups.ts'
import { isDictionary, isReference, type Pdf, put, readPdf, type Reference, rewrite, type Value, type Written } from './pdf.ts'

/** The fonts from which browsers take emoji that are pictures, and how many px the size of a letter has in the finest of these. */
const FINEST: Readonly<Record<string, number>> = { 'Apple Color Emoji': 160, 'Noto Color Emoji': 109 }

const HEX = 16
/** What stands in a PDF in the digits of UTF-16. */
const wordsIn = (digits: string) => Buffer.from(digits, 'hex').swap16().toString('utf16le')
const digitsOf = (code: number, length: number) => code.toString(HEX).toUpperCase().padStart(length, '0')

/** What the letters of a font stand for, each by its own digits, from the table that goes with it. One letter can stand for several signs, such as a hand and its colour. */
export function meaningsIn(table: string): ReadonlyMap<string, string> {
  const all = new Map<string, string>()
  for (const [, first = '', last = first, words = ''] of table.matchAll(/^<(\w+)>(?: <(\w+)>)? <(\w{4,})>$/gm)) {
    // A line for more than one letter goes on from its last sign.
    const from = parseInt(first, HEX), signs = [...wordsIn(words)], means = signs.pop()?.codePointAt(0) ?? 0
    for (let code = from; code <= parseInt(last, HEX); code++) all.set(digitsOf(code, first.length), signs.join('') + String.fromCodePoint(means + code - from))
  }
  return all
}

interface Emoji {
  readonly font: Reference
  readonly family: string
  readonly words: string
  /** What draws it, the picture that this draws, and how much of the picture is seen. */
  readonly letter: Reference
  readonly picture: Reference
  readonly mask: Reference
}

function emojiIn(pdf: Pdf): readonly Emoji[] {
  const { under, follow, body } = pdf, objects = Array.from({ length: pdf.next }, (_, object) => ({ object }))
  const fonts = objects.flatMap(font => {
    const about = under(font, '/Subtype') === '/Type3' ? under(font, '/FontDescriptor') : undefined, name = isReference(about) ? /\/FontFamily \(([^()]*)\)/.exec(pdf.words(about))?.[1] : undefined, family = Object.keys(FINEST).find(known => name?.includes(known))
    return family ? [{ font, family }] : []
  })
  if (!fonts.length) return []
  // Where the words are not what the font has for a letter, such as those of a flag, they are said where it is drawn.
  const said = new Map<string, string>()
  for (const held of objects) {
    const named = follow(under(held, '/Resources', '/Font'))
    if (!isDictionary(named)) continue
    let font: Value | undefined, words = '', letters: string[] = []
    for (const [, name, meant, letter] of body(under(held, '/Contents') ?? held).matchAll(/(\/\S+) [\d.]+ Tf\b|\/ActualText <FEFF(\w+)>|<(\w\w)> Tj\b|\bEMC\b/g)) {
      if (name) font = named.get(name)
      else if (meant) { words = wordsIn(meant); letters = [] }
      else if (letter) letters.push(letter)
      else { if (words && letters.length === 1 && isReference(font)) said.set(`${font.object} ${letters[0]}`, words); words = '' }
    }
  }
  return fonts.flatMap(({ font, family }) => {
    const table = meaningsIn(body(under(font, '/ToUnicode'))), names = follow(under(font, '/Encoding', '/Differences'))
    // The list begins with the number of its first letter, which is always 0.
    return (Array.isArray(names) ? names.slice(1) : []).flatMap((name, code) => {
      const digits = digitsOf(code, 2), words = said.get(`${font.object} ${digits}`) ?? table.get(digits)
      const letter = under(font, '/CharProcs', String(name)), picture = under(font, '/Resources', '/XObject', /(\/\S+) Do\b/.exec(body(letter))?.[1] ?? ''), mask = under(picture, '/SMask')
      // A single sign, such as a heart, can be a letter as well. The one behind it asks for the emoji: https://unicode.org/reports/tr51/#Emoji_Variation_Sequences.
      return words && isReference(letter) && isReference(picture) && isReference(mask) ? [{ font, family, words: [...words].length > 1 ? words : `${words}\uFE0F`, letter, picture, mask }] : []
    })
  })
}

/** A letter as a picture, and where that lies around the place where the letter begins, in px. */
interface Drawn { readonly address: string; readonly left: number; readonly top: number }
/** Runs in the page. */
export function drawLetters(letters: readonly string[], family: string, size: number): readonly Drawn[] {
  return letters.map(letter => {
    const pen = document.createElement('canvas').getContext('2d', { willReadFrequently: true })!, ready = () => Object.assign(pen, { font: `${size}px "${family}"`, textAlign: 'left' })
    const reach = ready().measureText(letter), left = -Math.ceil(reach.actualBoundingBoxLeft), top = -Math.ceil(reach.actualBoundingBoxAscent)
    // A canvas forgets its font when it gets another size.
    Object.assign(pen.canvas, { width: Math.ceil(reach.actualBoundingBoxRight) - left, height: Math.ceil(reach.actualBoundingBoxDescent) - top })
    ready().fillText(letter, -left, -top)
    return { address: pen.canvas.toDataURL('image/png'), left, top }
  })
}

const AROUND = [-1, 0, 1].flatMap(down => [-1, 0, 1].map(across => ({ across, down })))
/**
 * The colours of a picture, and how much of each px is seen. One that is not
 * seen has the colour of those beside it: a viewer mixes them when it makes the
 * picture smaller, and black would show at its edge (get_neighbor_avg_color in
 * SkPDFBitmap.cpp).
 */
function inTwo({ width, height, channels, data }: Pixels): { readonly colours: Buffer; readonly seen: Buffer } {
  const RGB = 3, OPAQUE = 255, colours = Buffer.alloc(width * height * RGB), seen = Buffer.from(Array.from({ length: width * height }, (_, i) => (channels > RGB ? data[i * channels + RGB]! : OPAQUE)))
  for (let i = 0; i < seen.length; i++) {
    const x = i % width, from = seen[i] ? [i] : AROUND.flatMap(({ across, down }) => { const at = i + down * width + across; return x + across >= 0 && x + across < width && seen[at] ? [at] : [] })
    for (let c = 0; c < RGB; c++) colours[i * RGB + c] = from.reduce((sum, at) => sum + data[at * channels + c]!, 0) / Math.max(1, from.length)
  }
  return { colours, seen }
}

/** The same PDF with its emoji where the page has them, and as fine as their font has them. */
export async function withEmoji(sheet: Drawing, file: Buffer): Promise<Buffer> {
  const pdf = readPdf(file), now = new Map<number, Written>(), reach = new Map<number, readonly number[]>()
  for (const [family, emoji] of Map.groupBy(emojiIn(pdf), e => e.family)) {
    const size = FINEST[family]!, drawn = await sheet.run(drawLetters, emoji.map(e => e.words), family, size)
    for (const [i, { font, letter, picture, mask }] of emoji.entries()) {
      const { address, left, top } = drawn[i]!, pixels = readPng(Buffer.from(address.slice(address.indexOf(',') + 1), 'base64')), { width, height } = pixels, { colours, seen } = inTwo(pixels)
      const pictureIn = (space: string) => `/Type /XObject\n/Subtype /Image\n/Width ${width}\n/Height ${height}\n/ColorSpace ${space}\n/BitsPerComponent 8`
      now.set(picture.object, { words: `<<${pictureIn('/DeviceRGB')}\n/SMask ${mask.object} 0 R>>`, body: colours.toString('latin1') }).set(mask.object, { words: `<<${pictureIn('/DeviceGray')}>>`, body: seen.toString('latin1') })
      // A letter is drawn in the units of its font, and these go down.
      const px = 1 / (pdf.numbers(pdf.under(font, '/FontMatrix'))[0]! * size), was = pdf.body(letter), box = [left, top + height, left + width, top].map(n => n * px)
      now.set(letter.object, { words: pdf.words(letter), body: `${was.slice(0, was.indexOf('d0'))}d0\n${inPdf([width * px, 0, 0, -height * px, box[0]!, box[1]!])} cm\n${was.slice(was.lastIndexOf('/'))}` })
      const [x = 0, low = 0, right = 0, high = 0] = reach.get(font.object) ?? pdf.numbers(pdf.under(font, '/FontBBox'))
      reach.set(font.object, [Math.min(x, box[0]!), Math.max(low, box[1]!), Math.max(right, box[2]!), Math.min(high, box[3]!)])
    }
  }
  for (const [object, box] of reach) now.set(object, { words: put(pdf.words({ object }), '/FontBBox', `[${inPdf(box)}]`) })
  return now.size ? rewrite(file, now) : file
}
