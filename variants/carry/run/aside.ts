// Whether a site of React is its page with some letters a hair aside. A value that stands between other words is a text
// of its own in React. Chromium gives every text its place in whole 64ths of a px and draws letters in steps of a
// quarter, so one that stood at the end of such a step comes out one step further. Nothing else may differ.
import type { Page } from '../src/eyes/browser.ts'
import { readPng } from '../src/eyes/png.ts'

type Placed = readonly [what: string, x: number, y: number, width: number, height: number]
export interface Clip { readonly x: number; readonly y: number; readonly width: number; readonly height: number; readonly scale: number }
const GRAIN = 1 / 64

/** Runs in the page: where every letter stands, and every box. */
function places(): { letters: Placed[]; boxes: Placed[] } {
  const letters: Placed[] = [], boxes: Placed[] = [], walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), range = document.createRange()
  const at = (what: string, { x, y, width, height }: DOMRect): Placed => [what, x + scrollX, y + scrollY, width, height]
  for (let node = walker.nextNode() as Text | null; node; node = walker.nextNode() as Text | null) {
    if (node.parentElement!.closest('script, style, template')) continue
    for (let i = 0; i < node.data.length; i++) {
      if (!node.data[i]!.trim()) continue
      range.setStart(node, i); range.setEnd(node, i + 1)
      const r = range.getClientRects()[0]
      if (r) letters.push(at(node.data[i]!, r))
    }
  }
  for (const e of document.body.querySelectorAll('*')) if (e.id !== 'root' && !e.matches('script, style, link, template')) boxes.push(at(e.localName, e.getBoundingClientRect()))
  return { letters, boxes }
}

/** The things that stand elsewhere, or the first that stands too far away or is another one. */
function moved(is: readonly Placed[], was: readonly Placed[]): readonly Placed[] | string {
  const other = was.findIndex((w, i) => is[i]?.[0] !== w[0] || w.some((n, k) => k > 0 && Math.abs(Number(n) - Number(is[i]![k])) > GRAIN))
  if (other >= 0 || is.length !== was.length) return `${JSON.stringify(is[other] ?? is.at(-1))} stands there for ${JSON.stringify(was[other])}, and there are ${is.length} for ${was.length}`
  return was.filter((w, i) => w.some((n, k) => n !== is[i]![k]))
}

/** How many letters stand a hair aside, where that is all, or else what is not as it should be. */
export async function aside(react: Page, page: Page, clip: Clip): Promise<number | string> {
  const look = async (one: Page) => ({ ...await one.run(places), picture: readPng(Buffer.from(String((await one.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip }))['data']), 'base64')) })
  const [is, was] = [await look(react), await look(page)], letters = moved(is.letters, was.letters), boxes = moved(is.boxes, was.boxes)
  if (typeof letters === 'string') return `a letter: ${letters}`
  if (typeof boxes === 'string') return `a box: ${boxes}`
  const { width, height, channels, data } = was.picture
  if (is.picture.width !== width || is.picture.height !== height) return `the picture is ${is.picture.width}x${is.picture.height} and not ${width}x${height}`
  // The words in a field are no text of the page.
  const may = new Uint8Array(width * height), EDGE = 1
  for (const [, x, y, w, h] of [...letters, ...boxes.filter(([what]) => /^(?:select|input|textarea|button)$/.test(what))])
    for (let row = Math.max(0, Math.floor(y * clip.scale) - EDGE); row < Math.min(height, Math.ceil((y + h) * clip.scale) + EDGE); row++)
      may.fill(1, row * width + Math.max(0, Math.floor(x * clip.scale) - EDGE), row * width + Math.min(width, Math.ceil((x + w) * clip.scale) + EDGE))
  let left = 0, first = 0
  for (let i = width * height - 1; i >= 0; i--) if (!may[i] && [0, 1, 2].some(c => data[i * channels + c] !== is.picture.data[i * is.picture.channels + c])) { left++; first = i }
  return left ? `${left} points are others where nothing stands elsewhere, the first at ${(first % width) / clip.scale},${Math.floor(first / width) / clip.scale}` : letters.length
}
