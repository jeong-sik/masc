// The last things that are done to a PDF, after the browser has written it.
import type { Pixels } from '../eyes/png.ts'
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

/** The same page on paper of exactly its size, with its groups where every viewer finds them, and the same bytes for the same page. */
export function finish(file: Buffer, { width, height, titled, bleed }: Sheet): Buffer {
  const pdf = readPdf(file), { under, words } = pdf, now = inPageSpace(pdf), about = under(pdf.trailer, '/Info'), contents = under(pdf.page, '/Contents')
  // The day and the program tell of the machine, and the day is never the same twice.
  const told = titled ? /\/(?:CreationDate|ModDate) \([^()]*\)\s*/g : /\/(?:CreationDate|ModDate|Title) \([^()]*\)\s*/g
  if (isReference(about)) now.set(about.object, { words: put(words(about).replace(told, ''), '/Creator', '(Design Studio)') })
  // Chromium takes the nearest whole points for its paper, and then the nearest dots. Where that is more than the sheet, it draws nothing on the line that is left.
  const by = (bleed?.around ?? 0) * POINT, [across, down] = [width * POINT, height * POINT], [left = 0, low = 0, right = 0, high = 0] = pdf.numbers(under(pdf.page, '/MediaBox'))
  const end = Math.min(right, left + across + 2 * by), foot = Math.max(low, high - down - 2 * by), boxes = new Map([['/MediaBox', [left, foot, end, high]]])
  if (bleed && isReference(contents)) {
    const drawn = now.get(contents.object) ?? { words: words(contents), body: pdf.body(contents) }
    boxes.set('/BleedBox', [left, foot, end, high]).set('/TrimBox', [left + by, high - by - down, left + by + across, high - by])
    now.set(contents.object, { ...drawn, body: `q\n${inPdf(bleed.colour.map(n => n / 255))} rg\n${inPdf([left, foot, end - left, high - foot])} re\nf\nQ\n${drawn.body}` })
  }
  now.set(pdf.page.object, { words: [...boxes].reduce((page, [name, box]) => put(page, name, `[${inPdf(box)}]`), words(pdf.page)) })
  return rewrite(file, now)
}
