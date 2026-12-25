// Draws a page at the sizes it is meant for, and tells what came out: the
// picture, and the facts read from the page and from its pixels.
import type { Browser, Page } from './browser.ts'
import { type Counts, countsOf } from './counts.ts'
import { fromHex, fromRgb, toHex, toRgb } from '../colour.ts'
import { type Fault, faultsOf, ratio } from './checks.ts'
import { type Facts, readPage } from './page.ts'
import { behind, type Patch, patches, type Tally, tally } from './palette.ts'
import { readPng } from './png.ts'
import { readStyles, type Written } from './styles.ts'

export interface Frame {
  readonly width: number
  /** What a screen shows at once, or the whole of a poster, card or slide. */
  readonly height: number
  /** A poster ends where its frame ends; a page goes on below it. */
  readonly fixed: boolean
  readonly dark: boolean
}

/** The family that was asked for, and the ones that drew the letters. */
export interface Drawn { readonly asked: string; readonly drew: readonly string[] }

export interface Seen {
  readonly frame: Frame
  /** The part of the page that was drawn. */
  readonly whole: Region
  readonly facts: Facts
  readonly tally: Tally
  readonly palette: readonly Patch[]
  readonly counts: Counts
  readonly faults: readonly Fault[]
}

export interface Region { readonly x: number; readonly y: number; readonly width: number; readonly height: number }

export interface Drawing {
  run: Page['run']
  /** Lays the page out for this frame and reads it. */
  see(frame: Frame): Promise<Seen>
  /** The picture of the frame that was seen last. */
  picture(region?: Region, scale?: number): Promise<Buffer>
  /** Where an element of the last frame lies. */
  find(selector: string): Promise<Region | undefined>
  fonts(): Promise<Drawn[]>
  styles(): Promise<Written[]>
  /** Addresses the page asked for. None was answered. */
  readonly refused: readonly string[]
  close(): Promise<void>
}

const TALLEST = 16_000   // Beyond this Chromium draws nothing.
const HALF = 0.5         // Areas of colour are read from a picture half as wide.
const QUALITY = 86

// Entrances are drawn as they end, and what never ends as it starts.
function settle(): void {
  for (const a of document.getAnimations()) {
    try { a.finish() } catch { a.pause(); a.currentTime = 0 }
  }
}

function placed(selector: string): Region | null {
  const e = document.querySelector(selector)
  if (!e) return null
  const r = e.getBoundingClientRect()
  return { x: r.left + scrollX, y: r.top + scrollY, width: r.width, height: r.height }
}

export async function draw(browser: Browser, html: string): Promise<Drawing> {
  const page: Page = await browser.open()
  const refused: string[] = []
  const shoot = async (clip: Region, scale: number, format: Record<string, unknown>) => {
    const { data } = await page.call('Page.captureScreenshot', { ...format, captureBeyondViewport: true, clip: { ...clip, scale } })
    return Buffer.from(String(data), 'base64')
  }
  const lay = async ({ width, height, dark }: Frame) => {
    await page.call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
    await page.call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: dark ? 'dark' : 'light' }] })
    await page.run(settle)
    // Another width can need letters that no earlier one did.
    await page.run(async () => { await document.fonts.ready })
  }
  let whole: Region = { x: 0, y: 0, width: 0, height: 0 }
  try {
    await page.call('Page.enable')
    await page.call('Emulation.setScriptExecutionDisabled', { value: true })
    page.on('Fetch.requestPaused', ({ requestId, request }) => {
      const { url } = request as { url: string }
      if (!refused.includes(url)) refused.push(url)
      void page.call('Fetch.failRequest', { requestId, errorReason: 'BlockedByClient' }).catch(() => undefined)
    })
    await page.call('Fetch.enable', { patterns: [{ urlPattern: '*' }] })
    const { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }
    const loaded = page.once('Page.loadEventFired')
    await page.call('Page.setDocumentContent', { frameId: frameTree.frame.id, html })
    await loaded
  } catch (problem) { await page.close().catch(() => undefined); throw problem }

  return {
    refused,
    run: page.run,
    async see(frame) {
      await lay(frame)
      const read = await page.run(readPage)
      whole = { x: 0, y: 0, width: frame.width, height: Math.min(TALLEST, frame.fixed ? frame.height : Math.max(frame.height, read.height)) }
      const pixels = readPng(await shoot(whole, HALF, { format: 'png', optimizeForSpeed: true })), counted = tally(pixels), palette = patches(counted)
      // Styles do not say what is behind words over a picture; the pixels do.
      const facts = { ...read, lines: read.lines.map(l => {
        if (l.under) return l
        const seen = behind(pixels, HALF, l, toRgb(fromHex(l.colour)!), rgb => ratio(l.colour, toHex(fromRgb(rgb))))
        return seen ? { ...l, under: toHex(fromRgb(seen)) } : l
      }) }
      return { frame, whole, facts, tally: counted, palette, counts: countsOf(facts, palette), faults: faultsOf(facts, frame) }
    },
    picture: (region = whole, scale = 1) => shoot(region, scale, { format: 'webp', quality: QUALITY }),
    find: async selector => (await page.run(placed, selector)) ?? undefined,
    styles: () => page.run(readStyles),
    async fonts() {
      await page.call('DOM.enable')
      await page.call('CSS.enable')
      const { root } = await page.call('DOM.getDocument', { depth: 0 }) as { root: { nodeId: number } }
      const marks = await page.run(() => [...document.querySelectorAll('[data-eyes]')].map(e => [e.getAttribute('data-eyes')!, getComputedStyle(e).fontFamily.split(',')[0]!.replace(/["']/g, '').trim()] as const))
      const drawn: Drawn[] = []
      for (const [mark, asked] of marks) {
        const { nodeId } = await page.call('DOM.querySelector', { nodeId: root.nodeId, selector: `[data-eyes="${mark}"]` }) as { nodeId: number }
        const { fonts } = await page.call('CSS.getPlatformFontsForNode', { nodeId }) as { fonts: { familyName: string; glyphCount: number }[] }
        drawn.push({ asked, drew: fonts.toSorted((a, b) => b.glyphCount - a.glyphCount).map(f => f.familyName) })
      }
      return drawn
    },
    close: () => page.close(),
  }
}
