// Draws a page at the sizes it is meant for, and tells what came out: the
// picture, and the facts read from the page and from its pixels.
import { GIVEN, MARK, OF } from '../expand.ts'
import { lengthOf } from '../frames.ts'
import type { Browser, Page } from './browser.ts'
import { type Counts, countsOf } from './counts.ts'
import type { Measured } from './checks.ts'
import { readCuts, type Used } from './cuts.ts'
import { FAINT, type Figured, figured, groundAround } from './figures.ts'
import { bothShow, type Lettered, letters, loudOn, paintLetters, showLetters } from './ink.ts'
import { measure } from './measure.ts'
import { type Placed, readNodes } from './nodes.ts'
import { type Facts, readPage } from './page.ts'
import { type Patch, patches, type Tally, tally } from './palette.ts'
import { ownColours, PHOTOGRAPH } from './photographs.ts'
import { type Pixels, readPng } from './png.ts'
import { type Prints, prints } from './prints.ts'
import { largestRoom, type Room } from './room.ts'
import { readStyles, type Written } from './styles.ts'
import { type Unread, unreadOf } from './unread.ts'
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
  /** What stands on it and was not measured. */
  readonly unread: readonly Unread[]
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
  /** The same, point by point. */
  pixels(region?: Region, scale?: number): Promise<Pixels>
  /** Brings all that moves to its end. */
  settle(): Promise<void>
  /** Runs a function in the page as it is laid out now. */
  readonly run: Page['run']
  /** Asks the browser itself something about the page. */
  readonly call: Page['call']
  /** Where an element of the last frame lies. */
  find(selector: string): Promise<Region | undefined>
  fonts(): Promise<Drawn[]>
  styles(): Promise<Written[]>
  /** Addresses the page asked for, as they are written in it. None was answered. */
  readonly refused: readonly string[]
  close(): Promise<void>
}

export const TALLEST = 16_000   // A picture of more rows is not drawn by Chromium.
const HALF = 0.5         // Areas of colour are read from a picture half as wide.
// A drawing from close by, with so much around it in px. The lines of an icon can be half a pixel thin, those of something larger are not.
const ICON = 48, CLOSER = 4, CLOSE = 2, EDGE = 4
export const QUALITY = 86

// Entrances are drawn as they end. What never ends is drawn in the first quarter of its round in which it shows most.
function settle(): void {
  for (const a of document.getAnimations()) {
    try { a.finish() } catch {
      const { effect } = a, { delay = 0, duration } = effect?.getTiming() ?? {}, round = typeof duration === 'number' ? duration : 0
      const go = (quarter: number) => { a.currentTime = delay + (round * quarter) / 4 }
      const shows = (quarter: number) => { go(quarter); return effect instanceof KeyframeEffect && effect.target ? Number(getComputedStyle(effect.target, effect.pseudoElement).opacity) : 1 }
      a.pause()
      go([1, 2, 3].reduce((best, quarter) => (shows(quarter) > shows(best) ? quarter : best), 0))
    }
  }
}

// Far down a page a browser leaves such boxes empty until somebody scrolls there, and a picture is taken without scrolling.
// This sheet does not come with the page that is given out.
function drawAll(): void {
  const all = new CSSStyleSheet()
  all.replaceSync('*:not([hidden]) { content-visibility: visible !important }')
  document.adoptedStyleSheets.push(all)
}

function placed(selector: string): Region | null {
  const e = document.querySelector(selector)
  if (!e) return null
  const r = e.getBoundingClientRect()
  return { x: r.left + scrollX, y: r.top + scrollY, width: r.width, height: r.height }
}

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

/** What has its colour from what holds it begins to change when that has ended, and so on down. */
function settleAll(): void {
  const DEEPEST = 20
  for (let i = 0; i < DEEPEST && document.getAnimations().some(a => a.playState === 'running'); i++) settle()
}
settleAll.uses = [settle]

export async function draw(browser: Browser, html: string): Promise<Drawing> {
  const page: Page = await browser.open()
  const refused: string[] = []
  const shoot = async (clip: Region, scale: number, format: Record<string, unknown>) => {
    // Places in a picture are counted from the left end of the page. To draw what is below the screen a browser lays the page
    // out anew at another width, and loses the place of one that begins at its right side.
    const { data } = await page.call('Page.captureScreenshot', { ...format, captureBeyondViewport: !begins.back, clip: { ...clip, x: clip.x + begins.aside, scale } })
    return Buffer.from(String(data), 'base64')
  }
  const lay = async ({ width, height, dark }: Frame) => {
    await page.call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
    await page.call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: dark ? 'dark' : 'light' }] })
    await page.run(settle)
    // Another width can need letters that no earlier one did.
    await page.run(async () => { await document.fonts.ready })
  }
  let whole: Region = { x: 0, y: 0, width: 0, height: 0 }, begins: Pick<Facts, 'back' | 'aside'> = { back: false, aside: 0 }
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
    await page.run(drawAll)
  } catch (problem) { await page.close().catch(() => undefined); throw problem }

  return {
    refused, run: page.run, call: page.call,
    settle: () => page.run(settleAll),
    pixels: async (region = whole, scale = 1) => readPng(await shoot(region, scale, { format: 'png', optimizeForSpeed: true })),
    async wants(frame) { await lay(frame); return page.run(readCuts) },
    async carry(rules) {
      await page.run((text: string) => { document.querySelector('style[data-from="fonts"]')!.textContent = text }, rules)
      // A font is read when words ask for it.
      await page.run(async () => { document.body.getBoundingClientRect(); await document.fonts.ready })
    },
    async see(frame) {
      await lay(frame)
      const facts = await page.run(readPage, MARK), nodes = await page.run(readNodes, MARK), worn = await page.run(readWorn, MARK, OF, GIVEN)
      whole = { x: 0, y: 0, width: frame.width, height: Math.min(facts.back ? frame.height : TALLEST, lengthOf(frame, facts.height)) }
      begins = facts
      const pixels = async (region = whole, scale = HALF) => readPng(await shoot(region, scale, { format: 'png', optimizeForSpeed: true }))
      const painted = async (colour: string, shadows = false) => { await page.run(paintLetters, colour, shadows); return pixels() }
      const shot = await pixels(), counted = tally(shot), palette = patches(counted)
      const own = PHOTOGRAPH.test(html) ? await ownColours(page, shot, pixels) : counted
      const bare = await painted('transparent'), figures: Figured[] = []
      for (const f of facts.figures.filter(f => !f.behind)) {
        const far = figured(f, bare, HALF)
        if (!far) continue
        if (far.strongest >= FAINT) { figures.push(far); continue }
        const x = Math.max(0, f.x - EDGE), y = Math.max(0, f.y - EDGE), scale = Math.max(f.w, f.h) > ICON ? CLOSE : CLOSER
        const near = await pixels({ x, y, width: f.w + 2 * EDGE, height: f.h + 2 * EDGE }, scale)
        figures.push(figured({ ...f, x: f.x - x, y: f.y - y }, near, scale) ?? far)
      }
      // Over a picture or a gradient no style tells what is around a field.
      const controls = facts.controls.map(c => (c.bounds && !c.bounds.on ? { ...c, bounds: { ...c.bounds, on: groundAround(c.bounds, bare, HALF) ?? null } } : c))
      const loud = loudOn(palette), shade = [...facts.lines, ...facts.typed].some(l => l.cast && l.within) ? await painted('transparent', true) : undefined
      const drawn = { shot, bare, shade, painted: await painted(loud), loud, scale: HALF }
      await page.run(showLetters)
      // Letters that fade in would otherwise be fading when the picture is taken.
      await page.run(settle)
      const room = largestRoom(shot), lines = facts.lines.map(l => letters(l, drawn)), typed = facts.typed.map(t => letters(t, drawn)), meetings = facts.meetings.filter(m => bothShow(m, facts.lines, drawn))
      const blank = counted.bins.length === 1 && !lines.some(l => l.shown)
      return {
        frame, whole, facts, lines, nodes, worn, prints: prints(await pixels(whole, 1)), tally: own, palette, counts: countsOf(facts, patches(own), frame),
        room: room && { x: room.x / HALF, y: room.y / HALF, width: room.width / HALF, height: room.height / HALF },
        measured: measure({ facts: { ...facts, controls }, lines, typed, meetings, figures, frame, blank }), unread: [...facts.unread, ...unreadOf(facts, lines)],
      }
    },
    picture: (region = whole, scale = 1) => shoot(region, scale, { format: 'webp', quality: QUALITY }),
    async find(selector) {
      const at = await page.run(placed, selector)
      if (!at || !begins.back) return at ?? undefined
      // Of such a page no more than its screen is drawn.
      const x = Math.max(0, at.x), y = Math.max(0, at.y), width = Math.min(whole.width, at.x + at.width) - x, height = Math.min(whole.height, at.y + at.height) - y
      return width > 0 && height > 0 ? { x, y, width, height } : undefined
    },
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
