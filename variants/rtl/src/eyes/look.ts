// Draws a page at the sizes it is meant for, and tells what came out: the
// picture, and the facts read from the page and from its pixels.
import { GIVEN, MARK, OF } from '../expand.ts'
import { lengthOf } from '../frames.ts'
import type { Browser, Page } from './browser.ts'
import { type Counts, countsOf } from './counts.ts'
import type { Measured } from './checks.ts'
import { readCuts, type Used } from './cuts.ts'
import { figured } from './figures.ts'
import { bothShow, hideLetters, type Lettered, letters, showLetters } from './ink.ts'
import { measure } from './measure.ts'
import { type Placed, readNodes } from './nodes.ts'
import { type Facts, readPage } from './page.ts'
import { type Patch, patches, type Tally, tally } from './palette.ts'
import { ownColours, PHOTOGRAPH } from './photographs.ts'
import { readPng } from './png.ts'
import { type Prints, prints } from './prints.ts'
import { largestRoom, type Room } from './room.ts'
import { FAR, goesLeft, holdLeft, letGo } from './side.ts'
import { readStyles, type Written } from './styles.ts'
import { readWorn, type Worn } from './worn.ts'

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
  /** The lines of its words, each with what it stands on. */
  readonly lines: readonly Lettered[]
  readonly nodes: readonly Placed[]
  /** Why each of them looks as it does. */
  readonly worn: Worn
  /** Tells whether two drawings are the same to the pixel, and where not. */
  readonly prints: Prints
  /** The colours that the page paints itself, without those of its photographs. */
  readonly tally: Tally
  /** All that are on the picture. */
  readonly palette: readonly Patch[]
  readonly counts: Counts
  /** Held against what every drawing promises. */
  readonly measured: readonly Measured[]
  /** The largest place with nothing on it. */
  readonly room: Room | undefined
}

export interface Region { readonly x: number; readonly y: number; readonly width: number; readonly height: number }

export interface Drawing {
  /** Lays the page out for this frame, and tells which fonts its words ask for. */
  wants(frame: Frame): Promise<Used[]>
  /** Gives the page these fonts, as the rules of a style sheet. */
  carry(rules: string): Promise<void>
  /** Lays the page out for this frame and reads it. */
  see(frame: Frame): Promise<Seen>
  /** The picture of the frame that was seen last. */
  picture(region?: Region, scale?: number): Promise<Buffer>
  /** Where an element of the last frame lies on the page. */
  find(selector: string): Promise<Region | undefined>
  fonts(): Promise<Drawn[]>
  styles(): Promise<Written[]>
  /** Addresses the page asked for, as they are written in it. None was answered. */
  readonly refused: readonly string[]
  close(): Promise<void>
}

export const TALLEST = 16_000   // A picture of more rows is not drawn by Chromium.
const HALF = 0.5         // Areas of colour are read from a picture half as wide.
export const QUALITY = 86

// Entrances are drawn as they end, and what never ends as it starts.
function settle(): void {
  for (const a of document.getAnimations()) {
    try { a.finish() } catch { a.pause(); a.currentTime = 0 }
  }
}

function placed(selector: string): Region | null {
  const e = document.querySelector(selector)
  if (!e) return null
  // Nobody can scroll to what lies before the beginning of a page, and Chromium takes no picture from there.
  const r = e.getBoundingClientRect(), left = r.left + scrollX, right = r.right + scrollX, back = goesLeft()
  const x = back ? left : Math.max(0, left), y = Math.max(0, r.top + scrollY), end = back ? Math.min(innerWidth, right) : right
  return { x, y, width: Math.max(0, end - x), height: Math.max(0, r.bottom + scrollY - y) }
}
placed.uses = [goesLeft]

/**
 * Where a page seems to come from. Nobody has this name (RFC 6761, 6.4), so
 * what a page looks for beside itself is asked for like any other address, and
 * its author hears that it is not there.
 */
const HERE = 'http://sheet.invalid/'
/** What a browser asks for by itself: the icon of a site, and the page once more for its own tools when the fonts are read. */
const UNASKED = new Set([HERE, `${HERE}favicon.ico`])
/**
 * No script runs, by a rule that the browser hands on to every frame whose
 * content the page brings along. Switching scripts off, as `open` does, reaches
 * only what lives in the process of the page.
 */
const POLICY = "script-src 'none'"

/** An address as it was written: without the place of the page, and with its letters. */
function asWritten(url: string): string {
  const own = url.startsWith(HERE) ? url.slice(HERE.length) : url
  try { return decodeURI(own) } catch { return own }
}

export async function draw(browser: Browser, html: string): Promise<Drawing> {
  const page: Page = await browser.open()
  const refused: string[] = []
  const shoot = async (clip: Region, scale: number, format: Record<string, unknown>) => {
    const left = await page.run(holdLeft, FAR)
    const { data } = await page.call('Page.captureScreenshot', { ...format, captureBeyondViewport: true, clip: { ...clip, x: clip.x + left, scale } })
    if (left) await page.run(letGo)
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
    let given = false
    page.on('Fetch.requestPaused', ({ requestId, request, resourceType }) => {
      const { url } = request as { url: string }
      // The first page that is asked for is the one to draw.
      if (!given && resourceType === 'Document') {
        given = true
        const responseHeaders = [{ name: 'Content-Type', value: 'text/html; charset=utf-8' }, { name: 'Content-Security-Policy', value: POLICY }]
        void page.call('Fetch.fulfillRequest', { requestId, responseCode: 200, responseHeaders, body: Buffer.from(html).toString('base64') }).catch(() => undefined)
        return
      }
      const address = asWritten(url)
      if (!UNASKED.has(url) && !refused.includes(address)) refused.push(address)
      // A page that wants to be another one, by a refresh, stays where it is
      // when that is called off. Refused, it would become a page that tells of an error.
      void page.call('Fetch.failRequest', { requestId, errorReason: resourceType === 'Document' ? 'Aborted' : 'BlockedByClient' }).catch(() => undefined)
    })
    await page.call('Fetch.enable', { patterns: [{ urlPattern: '*' }] })
    // The empty page that stands there first is loaded too, so it has to be known which one was.
    const loads: unknown[] = []
    page.on('Page.lifecycleEvent', ({ name, loaderId }) => { if (name === 'load') loads.push(loaderId) })
    await page.call('Page.setLifecycleEventsEnabled', { enabled: true })
    const { loaderId, errorText } = await page.call('Page.navigate', { url: HERE })
    if (errorText) throw new Error(`the page was not laid out: ${String(errorText)}`)
    while (!loads.includes(loaderId)) await page.once('Page.lifecycleEvent')
  } catch (problem) { await page.close().catch(() => undefined); throw problem }

  return {
    refused,
    async wants(frame) { await lay(frame); return page.run(readCuts) },
    async carry(rules) {
      await page.run((text: string) => { document.querySelector('style[data-from="fonts"]')!.textContent = text }, rules)
      // A font is read when words ask for it.
      await page.run(async () => { document.body.getBoundingClientRect(); await document.fonts.ready })
    },
    async see(frame) {
      await lay(frame)
      const facts = await page.run(readPage, MARK), nodes = await page.run(readNodes, MARK), worn = await page.run(readWorn, MARK, OF, GIVEN)
      whole = { x: 0, y: 0, width: frame.width, height: Math.min(TALLEST, lengthOf(frame, facts.height)) }
      const pixels = async (scale = HALF) => readPng(await shoot(whole, scale, { format: 'png', optimizeForSpeed: true }))
      const shot = await pixels(), counted = tally(shot), palette = patches(counted)
      const own = PHOTOGRAPH.test(html) ? await ownColours(page, shot, pixels) : counted
      await page.run(hideLetters)
      const bare = await pixels()
      await page.run(showLetters)
      // Letters that fade in would otherwise be fading when the picture is taken.
      await page.run(settle)
      const room = largestRoom(shot), lines = facts.lines.map(l => letters(l, shot, bare, HALF)), meetings = facts.meetings.filter(m => bothShow(m, shot, bare, HALF))
      return { frame, whole, facts, lines, nodes, worn, prints: prints(await pixels(1)), tally: own, palette, counts: countsOf(facts, patches(own), frame), room: room && { x: room.x / HALF, y: room.y / HALF, width: room.width / HALF, height: room.height / HALF }, measured: measure({ facts, lines, meetings, figures: figured(facts.figures, bare, HALF), frame }) }
    },
    picture: (region = whole, scale = 1) => shoot(region, scale, { format: 'webp', quality: QUALITY }),
    find: async selector => (await page.run(placed, selector)) ?? undefined,
    styles: () => page.run(readStyles),
    async fonts() {
      await page.call('DOM.enable')
      await page.call('CSS.enable')
      const { root } = await page.call('DOM.getDocument', { depth: 0 }) as { root: { nodeId: number } }
      const marks = await page.run(() => [...document.querySelectorAll('[data-eyes]')].map(e => [e.getAttribute('data-eyes')!, getComputedStyle(e).fontFamily.split(',')[0]!.replace(/["']/g, '').trim()] as const))
      // A family can have one place for its Hangul and one for its other letters.
      const drawn = new Map<string, Map<string, number>>()
      for (const [mark, asked] of marks) {
        const { nodeId } = await page.call('DOM.querySelector', { nodeId: root.nodeId, selector: `[data-eyes="${mark}"]` }) as { nodeId: number }
        const { fonts } = await page.call('CSS.getPlatformFontsForNode', { nodeId }) as { fonts: { familyName: string; glyphCount: number }[] }
        const drew = drawn.get(asked) ?? new Map<string, number>()
        for (const { familyName, glyphCount } of fonts) drew.set(familyName, (drew.get(familyName) ?? 0) + glyphCount)
        drawn.set(asked, drew)
      }
      return [...drawn].map(([asked, drew]) => ({ asked, drew: [...drew].sort((a, b) => b[1] - a[1]).map(([family]) => family) }))
    },
    close: () => page.close(),
  }
}
