// A sheet of a fixed size for people without the studio: as pictures without
// loss, and as a PDF whose letters are letters. The browser that drew it makes
// both, from the page that leaves with the release.
import { platform } from 'node:os'
import { crc32 } from 'node:zlib'
import { type Browser, BrowserGone } from '../eyes/browser.ts'
import { draw, type Drawing, type Frame, type Region, TALLEST } from '../eyes/look.ts'
import { readPng } from '../eyes/png.ts'
import { FAR, holdLeft, letGo } from '../eyes/side.ts'
import { nameOf } from '../frames.ts'
import type { Loss } from '../loss.ts'
import { groundOf, layGround } from './behind.ts'
import { withEmoji } from './emoji.ts'
import { type Bleed, edgeOf, finish } from './finish.ts'
import { inPx, raise, type Raised, sink } from './grounds.ts'
import { coarserThan, endLinks, hazierThan, keepDark, keepWhole, namesAt, type Odd, oddOnPaper, onSheet, softerThan } from './paper.ts'
import { readPdf } from './pdf.ts'
import { isSmooth, type Pictured, picturesOn } from './pictured.ts'
import { dotsOn, enlarged, fineOn, MM, type Size, written } from './sizes.ts'
import { inPath, type Parcel } from './tar.ts'

/** What can be asked for beside what every sheet gets. */
export interface Wish {
  readonly size?: Size | undefined
  /** How much is to be cut off around it, in mm. */
  readonly bleed?: number | undefined
}

/** What comes of a sheet, or a part of that. */
export interface Printed {
  readonly files: readonly Parcel[]
  readonly lost: readonly Loss[]
  /** How large each of them is, in a sentence. */
  readonly say: readonly string[]
}

/** Told once for all that is printed. */
export const INKS: Loss = { in: 'print/', what: 'colours', outcome: 'approximated', say: 'They are sRGB there. The printer turns them into inks.' }
/**
 * For whoever hears that a page took too much. On a Mac the whole font of the
 * emoji goes along once for each of their sizes (SerializeOopTypeface in
 * metafile_utils.cc). It has 180 MB: eight sizes took 4.8 GB in all, and eleven
 * could not be printed.
 */
export const OF_EMOJI = platform() === 'darwin' ? ' On a Mac each size in which emoji stand takes hundreds of MB.' : ''

const PX = 96   // In an inch, wherever CSS says px.
/** Under so many dots to an inch a picture looks soft on paper. */
const SOFT = 150
/** Skia draws the shadows of a PDF with so many dots to an inch. */
const SHADED = 300
/** It blurs a shadow over so many dots and no further, however many of them a px has (SkBlurMaskFilterImpl::computeXformedDeviceSigma). */
const BLURRED = 256
/** The same for what is blurred itself (SkBlurImageFilter.cpp, kMaxSigma). */
const HAZY = 532

const TOLD: Readonly<Record<Odd['why'], readonly [Loss['outcome'], string]>> = {
  words: ['frozen', 'It has a filter, so it is a picture there with 300 dots to an inch, and its words cannot be selected or found.'],
  filter: ['frozen', 'It has a filter, so it is a picture there with 300 dots to an inch.'],
  shadow: ['frozen', 'Its soft shadow is a picture there with 300 dots to an inch.'],
  behind: ['dropped', 'A PDF cannot blur what lies behind something, so that shows through it as sharp as it is.'],
  lighter: ['dropped', 'A PDF does not know plus-lighter, so it covers what lies behind it. Of what a PDF knows, screen comes closest.'],
  emoji: ['approximated', 'On a Mac an emoji under a filter, and the soft shadow of one, stand an eighth of its size too high there, and what stands out can be cut off. A picture in its place lies where it should.'],
}
const RAISED: Readonly<Record<Raised['as'], string>> = { whole: 'It', ground: 'What it is filled with', mask: 'What it is cut out by', shadow: 'Its shadow inside' }
const SOFTER: Readonly<Record<Pictured['as'], (dots: number) => string>> = {
  itself: dots => `This picture has ${dots} dots to an inch there. One with more px is sharper on paper, up to 300, unless it is turned in space.`,
  ground: dots => `What it is filled with, or its wavy line, is a picture there with ${dots} dots to an inch.`,
  mask: dots => `What it is cut out by is a picture there with ${dots} dots to an inch.`,
  letter: dots => `Its emoji are pictures there with ${dots} dots to an inch.`,
  program: () => 'It is turned in space, so its gradient is a program there. Chrome and Preview draw that as it is, and other programs can show other colours, or none.',
}

async function pictureOf(sheet: Drawing, { width, height }: Frame, scale: number): Promise<Buffer> {
  const left = await sheet.run(holdLeft, FAR)
  const { data } = await sheet.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: left, y: 0, width, height, scale } })
  if (left) await sheet.run(letGo)
  return Buffer.from(String(data), 'base64')
}

/** The same picture, which says how large it is on paper. A program that sets pages goes by that: https://www.w3.org/TR/png-3/#11pHYs. */
function onPaper(picture: Buffer, dots: number): Buffer {
  // It stands behind the first piece, which is always as long as this, and holds the dots of a metre both ways and the word for metre.
  const FIRST = 33, METRE = 1000, each = Math.round((dots / MM) * METRE), size = Buffer.alloc(4), piece = Buffer.from('pHYs\0\0\0\0\0\0\0\0\x01', 'latin1'), sum = Buffer.alloc(4)
  piece.writeUInt32BE(each, 4); piece.writeUInt32BE(each, 8)
  size.writeUInt32BE(piece.length - 4); sum.writeUInt32BE(crc32(piece))
  return Buffer.concat([picture.subarray(0, FIRST), size, piece, sum, picture.subarray(FIRST)])
}

/** Where to look for what it is called. An emoji stands out of its line. */
const middleOf = ({ x, y, width, height }: Region): Region => ({ x: x + width / 4, y: y + height / 4, width: width / 2, height: height / 2 })

const MOST_NAMED = 8
/** What happens to all of these in this file, if there are any. */
function lossOf(file: string, what: readonly string[], outcome: Loss['outcome'], say: string): readonly Loss[] {
  const all = [...new Set(what)], left = all.length - MOST_NAMED
  return all.length ? [{ in: file, what: `${all.slice(0, MOST_NAMED).join(', ')}${left > 0 ? ` and ${left} more` : ''}`, outcome, say }] : []
}

/** What is softer in the drawing than in this file, where a px has so many dots. */
async function harder(sheet: Drawing, file: string, dots: number): Promise<readonly Loss[]> {
  const say = (it: string, most: number) => `${it} harder there than in the drawing, as if its blur were ${Math.round(most)} px. A gradient in its place is as soft as it is drawn.`
  return [
    ...lossOf(file, await sheet.run(softerThan, BLURRED / dots), 'approximated', say('Its shadow is', BLURRED / dots)),
    ...lossOf(file, await sheet.run(hazierThan, HAZY / dots), 'approximated', say('It is', HAZY / dots)),
  ]
}

/** What its files are called. */
const stem = (frame: Frame) => inPath(nameOf(frame))
const inMm = (px: number) => Math.round((px / PX) * MM)

/** The sheet as large as it was drawn, which is also handed over by itself, and as large as its print needs it. */
async function picturesOf(sheet: Drawing, frame: Frame, size: Size | undefined): Promise<Printed & { readonly plain: Buffer; readonly sunk: readonly Raised[] }> {
  const { scale, paper, enough } = enlarged(frame, size), times = Number(scale.toFixed(2)), plain = await pictureOf(sheet, frame, 1), files: Parcel[] = [{ name: `images/${stem(frame)}.png`, data: plain }], say: string[] = [], lost: Loss[] = []
  const sunk = scale > 1 ? await sheet.run(sink, scale) : []
  if (sunk.length) await sheet.settle()
  if (scale > 1) {
    const picture = await pictureOf(sheet, frame, scale), across = picture.readUInt32BE(16), down = picture.readUInt32BE(20), dots = dotsOn(across, paper), large = `images/${stem(frame)}-${times}x.png`
    files.push({ name: large, data: onPaper(picture, dots) })
    say.push(`${large} has ${across}x${down} px, which is ${size?.unit === 'mm' ? `${dots} dots to an inch on ${Math.round(paper.width)}x${Math.round(paper.height)} mm` : fineOn(across, frame)}.`)
    const deep = (await sheet.run(coarserThan, scale)).map(one => ({ what: one.what, dots: Math.round((dots * one.times) / scale) })).filter(one => one.dots < SOFT)
    lost.push(...await harder(sheet, large, scale), ...[...Map.groupBy(deep, one => one.dots)].flatMap(([few, all]) => lossOf(large, all.map(one => one.what), 'approximated', `It is turned in space, so it has only ${few} dots to an inch there. In the PDF its letters and lines are as sharp as the rest.`)))
  }
  if (size && !enough) lost.push(...lossOf('images/', [written(size)], 'approximated', `The picture is ${times} times the drawing, and none is made larger. The PDF is as sharp at any size.`))
  return { plain, sunk, files, say, lost }
}

/** The sheet on one page of paper. The page is changed for it, and shows on a screen what it showed before. `sunk` was changed already. */
async function pageOf(sheet: Drawing, frame: Frame, bleed: Bleed | undefined, sunk: readonly Raised[]): Promise<Printed> {
  const { width, height, dark } = frame, around = bleed?.around ?? 0, at = `print/${stem(frame)}.pdf`
  await sheet.run(onSheet, width, height, around)
  await sheet.run(inPx)
  const mac = platform() === 'darwin', ground = await sheet.run(groundOf, width, height), whole = await sheet.run(keepWhole, width, height)
  if (typeof ground === 'object') await sheet.run(layGround, ground, width, height)
  if (dark) await sheet.run(keepDark)
  const links = await sheet.run(endLinks)
  await sheet.call('Emulation.setEmulatedMedia', { media: 'screen', features: [{ name: 'prefers-color-scheme', value: dark ? 'dark' : 'light' }] })
  await sheet.settle()
  const odd = Map.groupBy(await sheet.run(oddOnPaper, mac), o => o.why), raised = Map.groupBy([...sunk, ...await sheet.run(raise)], r => `${RAISED[r.as]} is a picture there with ${r.dots} dots to an inch.`)
  await sheet.settle()

  const paper = { paperWidth: (width + 2 * around) / PX, paperHeight: (height + 2 * around) / PX, marginTop: 0, marginBottom: 0, marginLeft: 0, marginRight: 0 }
  const printed = await sheet.call('Page.printToPDF', { ...paper, printBackground: true, displayHeaderFooter: false, preferCSSPageSize: true, generateTaggedPDF: true, pageRanges: '1' }).catch((problem: unknown) => { if (problem instanceof BrowserGone) throw problem; return undefined })
  if (!printed) return { files: [], say: [], lost: lossOf(at, ['the sheet'], 'dropped', `The browser could not print it.${OF_EMOJI} The pictures in images/ have all of it.`) }
  const file = finish(await withEmoji(sheet, Buffer.from(String(printed.data), 'base64')), { width, height, titled: await sheet.run(() => document.title.trim() !== ''), bleed }), pdf = readPdf(file), soft = picturesOn(pdf).filter(p => p.dots < SOFT && !isSmooth(pdf, p.picture))
  const names = await sheet.run(namesAt, soft.map(p => (p.as === 'letter' ? middleOf(p.at) : p.at)).map(place => ({ ...place, x: place.x - around, y: place.y - around })))
  return {
    files: [{ name: at, data: file }],
    say: [`${at} is one page of ${inMm(width)}x${inMm(height)} mm${around ? `, with ${inMm(around)} mm around it to cut off` : ''}.`],
    lost: [
      ...(whole ? [] : lossOf(at, ['html'], 'approximated', 'Something stands out of the sheet at its right or lower side, and the page moves when it is held together as one. So the sheet can be smaller there, or lack a line at its lower edge. Give html the size of the sheet and no margin.')),
      ...(ground === 'stays' ? lossOf(at, ['html'], 'approximated', 'What lies behind the page begins at the corner of the sheet there, wherever html begins. Give html no border, shadow or transform, and it lies where it should.') : []),
      ...lossOf(at, links, 'dropped', 'It leads to a page beside this one, which a sheet of paper does not have.'),
      ...[...odd].flatMap(([why, all]) => lossOf(at, all.map(o => o.what), ...TOLD[why])),
      ...[...raised].flatMap(([told, all]) => lossOf(at, all.map(r => r.what), 'frozen', told)),
      ...await harder(sheet, at, SHADED / PX),
      ...[...Map.groupBy(soft.map(({ as, dots }, i) => ({ told: SOFTER[as](Math.round(dots)), what: names[i]! })), s => s.told)].flatMap(([told, all]) => lossOf(at, all.map(s => s.what), 'approximated', told)),
    ],
  }
}

/** The colour that goes on around the sheet, or why there is none. */
function bleedOf(plain: Buffer, frame: Frame, mm: number): { readonly bleed: Bleed } | { readonly lost: readonly Loss[] } {
  const edge = edgeOf(readPng(plain)), around = Math.ceil((mm / MM) * PX)
  if ('colour' in edge) return { bleed: { around, colour: edge.colour } }
  const say = `The sheet has another colour at ${edge.other.join(',')} than at its upper left corner, so nothing can be added around it. Draw it as ${frame.width + 2 * around}x${frame.height + 2 * around} instead, with its ground and pictures up to that edge, and have ${around} px cut off on each side.`
  return { lost: lossOf(`print/${stem(frame)}.pdf`, [`${mm} mm to cut off`], 'dropped', say) }
}

/**
 * The pictures of a sheet, and then its page, which can take so much that the
 * browser is ended. Whoever asks has the pictures by then. `page` is the one
 * that leaves, and `frame` one of a fixed size.
 */
export async function* print(browser: Browser, page: string, frame: Frame, wish: Wish = {}): AsyncGenerator<Printed> {
  if (frame.height > TALLEST) { yield { files: [], say: [], lost: lossOf('print/', [nameOf(frame)], 'dropped', `A sheet can be ${TALLEST} px high, and this one is higher.`) }; return }
  const sheet = await draw(browser, page)
  try {
    await sheet.wants(frame)
    const { plain, sunk, ...pictures } = await picturesOf(sheet, frame, wish.size)
    yield pictures
    const cut = wish.bleed ? bleedOf(plain, frame, wish.bleed) : { lost: [] }
    const { lost, ...paper } = await pageOf(sheet, frame, 'bleed' in cut ? cut.bleed : undefined, sunk)
    yield { ...paper, lost: [...lost, ...('lost' in cut ? cut.lost : [])] }
  } finally { await sheet.close() }
}
