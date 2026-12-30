// The colours of a photograph or a poster that a foundation could begin with,
// each with the place where it is seen. They are candidates: which of them is
// the paper, the ink or the accent is for whoever reads this to say.
import type { Browser } from '../eyes/browser.ts'
import { TALLEST } from '../eyes/look.ts'
import { type Pixels, readPng } from '../eyes/png.ts'
import { putUp } from '../eyes/put-up.ts'
import { cutTo } from '../eyes/reading.ts'
import { refuse } from '../expression.ts'
import { type Area, candidates, type Spot } from './candidates.ts'

interface Size { readonly width: number; readonly height: number }

/** A larger picture is looked at as if it had so many points. Its letters can still be told from what they stand on, and the soft edges around them come down to a point or two. */
const POINTS = 2_000_000

function sizeOf(): Size {
  const [img] = document.images
  return { width: img?.naturalWidth ?? 0, height: img?.naturalHeight ?? 0 }
}

/** The points of a picture as a browser shows it: upright, in the colours of a screen, and clear where it is clear. */
function decoded(bytes: Uint8Array, browser: Browser): Promise<Size & { readonly shot: Pixels }> {
  // A browser finds out by the bytes whether it is a PNG or a picture of another kind.
  const html = '<!doctype html><style>img { position: fixed; inset: 0; width: 100vw; height: 100vh; image-rendering: pixelated }</style>' +
    `<img decoding="sync" src="data:image/png;base64,${Buffer.from(bytes).toString('base64')}">`
  return putUp(browser, html, async page => {
    const { width, height } = await page.run(sizeOf)
    if (!width || !height) return refuse('this is no picture that a browser can show, such as a PNG, a JPEG, a WebP, a GIF or an AVIF; if it is an SVG, import a picture that was taken of it')
    const scale = Math.min(1, Math.sqrt(POINTS / (width * height)), TALLEST / Math.max(width, height)), shown: Size = { width: Math.ceil(width * scale), height: Math.ceil(height * scale) }
    await page.call('Emulation.setDeviceMetricsOverride', { ...shown, deviceScaleFactor: 1, mobile: false })
    await page.call('Emulation.setDefaultBackgroundColorOverride', { color: { r: 0, g: 0, b: 0, a: 0 } })
    const { data } = await page.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, ...shown, scale: 1 } })
    return { width, height, shot: readPng(Buffer.from(String(data), 'base64')) }
  })
}

const PLACES = [
  ['at the top left', 'at the top', 'at the top right'],
  ['on the left', 'in the middle', 'on the right'],
  ['at the bottom left', 'at the bottom', 'at the bottom right'],
] as const
const third = (at: number, of: number): 0 | 1 | 2 => (at * 3 < of ? 0 : at * 3 < of * 2 ? 1 : 2)
const percent = (share: number): string => `${Number((share * 100).toPrecision(2))}%`

const named = ({ hex, isPainted }: Area): string => (isPainted ? hex : `${hex} and shades of it`)

/** What is seen on a picture, a line each. */
export async function coloursOf(bytes: Uint8Array, browser: Browser): Promise<readonly string[]> {
  const { width, height, shot } = await decoded(bytes, browser), { papers, inks, accents } = candidates(shot)
  // Of some files a browser knows the size and draws nothing, such as an AVIF
  // laid in tiles whose height is odd, which the tools of macOS write.
  if (!papers.length) return refuse('a browser draws nothing of this picture: it is clear all over, or its file breaks a rule of its format. If another program shows it, save it there as a PNG and import that')
  const inFull = (at: number, whole: number, shown: number) => Math.floor(((at + 0.5) * whole) / shown)
  const seenAt = (spot: Spot) => { const x = inFull(spot.x, width, shot.width), y = inFull(spot.y, height, shot.height); return `Seen at ${x},${y}, ${PLACES[third(y, height)][third(x, width)]}.` }
  return [
    `A picture of ${width} by ${height} points. Only its colours were read, and they are candidates: which of them is for what is yours to say.`,
    'For paper, the widest even grounds:',
    ...papers.map(p => `  ${named(p)}: ${percent(p.covers)} of the picture and ${percent(p.border)} of its edge. ${seenAt(p)}`),
    ...(inks.length ? ['For ink, what stands on these in small pieces, as letters do, and can be read there:'] : ['For ink, nothing stands on these in small pieces that can be read there.']),
    ...inks.map(i => `  ${i.hex} on ${i.on}: contrast ${cutTo(i.contrast, 2)}. ${seenAt(i)}`),
    ...(accents.length ? ['For accent, the most vivid areas besides the first paper:'] : ['For accent, nothing: besides the first paper no area is more than a grey. A colour that only thin letters have, as a link in a text does, is not looked for.']),
    ...accents.map(a => `  ${named(a)}: ${percent(a.covers)} of the picture. ${seenAt(a)}`),
  ]
}
