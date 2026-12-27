// The last things that are done to a PDF, after the browser has written it.
import type { Pixels } from '../eyes/png.ts'
import { alongLines, inOneGrey, ofLinesToo } from './fades.ts'
import { inPageSpace, inPdf } from './groups.ts'
import { isReference, put, readPdf, rewrite } from './pdf.ts'

/** Of a PDF, in a px of the page. */
const POINT = 72 / 96

export type Colour = readonly [red: number, green: number, blue: number]
/** What is cut off around a sheet, in px. Paper moves a little under the knife, so its ground has to go on beyond the edge. */
export interface Bleed { readonly around: number; readonly colour: Colour }

/** The one colour that a sheet has all along its edge, or the first place there that has another one. */
export function edgeOf({ width, height, channels, data }: Pixels): { readonly colour: Colour } | { readonly other: readonly [x: number, y: number] } {
  const NEAR = 2, [red = 0, green = 0, blue = 0] = data, colour: Colour = [red, green, blue]
  const other = (x: number, y: number) => colour.some((n, i) => Math.abs(data[(y * width + x) * channels + i]! - n) > NEAR)
  for (let x = 0; x < width; x++) for (const y of [0, height - 1]) if (other(x, y)) return { other: [x, y] }
  for (let y = 0; y < height; y++) for (const x of [0, width - 1]) if (other(x, y)) return { other: [x, y] }
  return { colour }
}

export interface Sheet {
  /** In px, without what is cut off. */
  readonly width: number
  readonly height: number
  /** A page without a title would be called by the address that it was drawn at. */
  readonly titled: boolean
  readonly bleed: Bleed | undefined
}

/** What sRGB says of itself in a profile: where its red, its green and its blue lie, and how much light a number stands for (IEC 61966-2-1). */
const SRGB = { rXYZ: [0.4361, 0.2225, 0.0139], gXYZ: [0.3851, 0.7169, 0.0971], bXYZ: [0.1431, 0.0606, 0.7141], rTRC: [2.4, 0.9479, 0.0521, 0.0774, 0.0405] }
/** A profile begins with a list of what it says, and where: https://www.color.org/specification/ICC.1-2022-05.pdf, 7.3. */
function saysSrgb(profile: Buffer): boolean {
  const LIST = 128, ENTRY = 12, ONE = 65536, NEAR = 0.001, all = Array.from({ length: profile.length > LIST ? profile.readUInt32BE(LIST) : 0 }, (_, i) => LIST + 4 + i * ENTRY)
  return Object.entries(SRGB).every(([name, numbers]) => {
    const entry = all.find(at => profile.toString('latin1', at, at + 4) === name), from = entry === undefined ? undefined : profile.readUInt32BE(entry + 4) + (name === 'rTRC' ? 12 : 8)
    return from !== undefined && from + numbers.length * 4 <= profile.length && numbers.every((n, i) => Math.abs(profile.readInt32BE(from + i * 4) / ONE - n) < NEAR)
  })
}
/**
 * A browser says of each picture that its colours are sRGB, and does not say it
 * of any other colour. A printer that takes those for something else would show
 * the picture of a ground in another colour than what is drawn beside it.
 */
function inOneSpace(file: Buffer): Buffer {
  const pdf = readPdf(file), same = Buffer.from(file)
  for (const { 0: said, 1: object, index } of file.toString('latin1').matchAll(/\[\/ICCBased (\d+) 0 R\]/g)) if (saysSrgb(Buffer.from(pdf.body({ object: Number(object) }), 'latin1'))) same.write('/DeviceRGB'.padEnd(said.length), index, 'latin1')
  return same
}

/** The same page on paper of exactly its size, written as every viewer reads it, and the same bytes for the same page. */
export function finish(written: Buffer, { width, height, titled, bleed }: Sheet): Buffer {
  const plain = inOneSpace(written), drawn = readPdf(plain), file = rewrite(plain, new Map([...alongLines(drawn), ...inOneGrey(drawn), ...ofLinesToo(drawn)])), pdf = readPdf(file), { under, words } = pdf, now = inPageSpace(pdf), about = under(pdf.trailer, '/Info'), contents = under(pdf.page, '/Contents')
  // The day and the program tell of the machine, and the day is never the same twice.
  const told = titled ? /\/(?:CreationDate|ModDate) \([^()]*\)\s*/g : /\/(?:CreationDate|ModDate|Title) \([^()]*\)\s*/g
  if (isReference(about)) now.set(about.object, { words: put(words(about).replace(told, ''), '/Creator', '(Design Studio)') })
  // Chromium takes the nearest whole points for its paper, and then the nearest dots. Where that is more than the sheet, it draws nothing on the line that is left.
  const by = (bleed?.around ?? 0) * POINT, [across, down] = [width * POINT, height * POINT], [left = 0, low = 0, right = 0, high = 0] = pdf.numbers(under(pdf.page, '/MediaBox'))
  const end = Math.min(right, left + across + 2 * by), foot = Math.max(low, high - down - 2 * by), boxes = new Map([['/MediaBox', [left, foot, end, high]]])
  if (bleed && isReference(contents)) {
    const page = now.get(contents.object) ?? { words: words(contents), body: pdf.body(contents) }
    boxes.set('/BleedBox', [left, foot, end, high]).set('/TrimBox', [left + by, high - by - down, left + by + across, high - by])
    now.set(contents.object, { ...page, body: `q\n${inPdf(bleed.colour.map(n => n / 255))} rg\n${inPdf([left, foot, end - left, high - foot])} re\nf\nQ\n${page.body}` })
  }
  now.set(pdf.page.object, { words: [...boxes].reduce((page, [name, box]) => put(page, name, `[${inPdf(box)}]`), words(pdf.page)) })
  return rewrite(file, now)
}
