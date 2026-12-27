// Draws a page at the sizes it is meant for, and tells what came out: the
// picture, and the facts read from the page and from its pixels.
import type { Asset } from '../compose.ts'
import { LOST, MARK, MEANT, OF, OURS } from '../expand.ts'
import { isPhone, lengthOf } from '../frames.ts'
import { sidesIn } from './box-sides.ts'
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
import { drawAll, rest, settleAll } from './rest.ts'
import { endOf, largestRoom, type Room } from './room.ts'
import { FAR, goesLeft, holdLeft, letGo } from './side.ts'
import { placesOf, strengths, strikesIn, type Struck } from './struck.ts'
import { readStyles, type Written } from './styles.ts'
import { type Unread, unreadOf } from './unread.ts'
import { BEGINS, readWorn, type Worn } from './worn.ts'

export interface Frame {
  readonly width: number
  /** What a screen shows at once, or the whole of a poster, card or slide. */
  readonly height: number
  /** A poster ends where its frame ends; a page goes on below it. */
  readonly fixed: boolean
  readonly dark: boolean
  /** It shows the parts of a draft beside each other, and not its page. */
  readonly parts?: true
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
  /** Where the last thing on it ends, if that is far above the end of the screen. */
  readonly ends: number | undefined
  /** Or else the largest place with nothing on it, if there is one that is worth telling. */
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
  /** Where an element of the last frame lies on the page. */
  find(selector: string): Promise<Region | undefined>
  fonts(): Promise<Drawn[]>
  styles(): Promise<Written[]>
  /** Addresses the page asked for, as they are written in it. None was answered. */
  readonly refused: readonly string[]
  close(): Promise<void>
}

export const TALLEST = 16_000   // A picture of more rows is not drawn by Chromium, and WebP has room for 16,383.
/** For an answer that shows more of a page than the largest picture holds, which is the one that is measured. */
export const MEASURED_TO = `whether words and drawings are too pale or covered was measured only in the first ${TALLEST}px of the page`
/** All of a page, also what its own picture leaves out because it is too long. */
export const allOf = ({ frame, whole, facts }: Pick<Seen, 'frame' | 'whole' | 'facts'>): Region => ({ ...whole, height: lengthOf(frame, facts.height) })
const HALF = 0.5         // Areas of colour are read from a picture half as wide.
/** Of 59 drawings of one screen 46 look right, and their last empty place is higher than any above by 11 hundredths of it at most. The others look cut short, and theirs is so by 16 to 47. */
const CUT_SHORT = 1 / 7
// A drawing from close by, with so much around it in px. The lines of an icon can be half a pixel thin, those of something larger are not.
const ICON = 48, CLOSER = 4, CLOSE = 2, EDGE = 4
export const QUALITY = 86

/**
 * As much of a length as fills whole points of a picture. Chromium mixes a point that lies only partly on the page
 * with what is beyond, by another share from picture to picture. The page has no such colour, and no light that flashes there.
 */
export const filling = (px: number, scale: number): number => Math.max(1, Math.floor(px * scale)) / scale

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
export function asWritten(url: string): string {
  const own = url.startsWith(HERE) ? url.slice(HERE.length) : url
  try { return decodeURI(own) } catch { return own }
}

const MAX_TOUCH_POINTS = 5

export type Emulation = {
  metrics: { width: number; height: number; deviceScaleFactor: number; mobile: boolean }
  touch: { enabled: true; maxTouchPoints: number } | { enabled: false }
  mouseTouch: { enabled: true; configuration: 'mobile' } | { enabled: false; configuration: 'desktop' }
  media: { features: { name: string; value: string }[] }
}

/**
 * CDP emulation settings for a frame. Phone frames enable touch and coarse-pointer/no-hover input via
 * `setTouchEmulationEnabled` + `setEmitTouchEventsForMouse`; non-phone frames reset both so nothing leaks
 * across frames. `mobile` stays `false` in `setDeviceMetricsOverride` so Blink does not enable
 * `shrinks_viewport_contents_to_fit`, which silently scales down overflowing phone pages and hides `spill`.
 */
export function emulationOf(frame: Frame): Emulation {
  const phone = isPhone(frame)
  return {
    // Keep deviceScaleFactor at 1 so PNG pixel dimensions stay 1:1 with CSS pixels for readPng/measure/find; `fineness` scales output pictures.
    metrics: { width: frame.width, height: frame.height, deviceScaleFactor: 1, mobile: false },
    touch: phone ? { enabled: true, maxTouchPoints: MAX_TOUCH_POINTS } : { enabled: false },
    mouseTouch: phone ? { enabled: true, configuration: 'mobile' } : { enabled: false, configuration: 'desktop' },
    media: { features: [{ name: 'prefers-color-scheme', value: frame.dark ? 'dark' : 'light' }] },
  }
}

/** A page that never was a phone is not told to put its finger away: up to Chromium 158 that takes the mouse of `--blink-settings` too. */
export async function emulate(page: Pick<Page, 'call'>, frame: Frame, wasPhone = false): Promise<void> {
  const { metrics, touch, mouseTouch, media } = emulationOf(frame)
  await page.call('Emulation.setDeviceMetricsOverride', metrics)
  if (touch.enabled || wasPhone) {
    await page.call('Emulation.setTouchEmulationEnabled', touch)
    await page.call('Emulation.setEmitTouchEventsForMouse', mouseTouch)
  }
  await page.call('Emulation.setEmulatedMedia', media)
}

/** What a page is given beside its text. One drawing can take more than one page, and each of them gets it. */
interface Given {
  /** Tells it something before it is laid out for any frame. */
  readonly begins?: (page: Page) => Promise<unknown>
  /** Pictures by the addresses, as they are written in the page, at which it asks for them. */
  readonly brings?: ReadonlyMap<string, Pick<Asset, 'type' | 'data'>>
}

/** Opens a page and lays this out in it. What else it asks for beside itself goes into `refused`. */
async function load(browser: Browser, html: string, { begins, brings }: Given, refused: string[]): Promise<Page> {
  const page: Page = await browser.open()
  try {
    await page.call('Page.enable')
    let given = false
    page.on('Fetch.requestPaused', ({ requestId, request, resourceType }) => {
      const { url } = request as { url: string }, address = asWritten(url), picture = brings?.get(address)
      const give = (type: string, body: Buffer, more: readonly { readonly name: string; readonly value: string }[] = []) =>
        void page.call('Fetch.fulfillRequest', { requestId, responseCode: 200, responseHeaders: [{ name: 'Content-Type', value: type }, ...more], body: body.toString('base64') }).catch(() => undefined)
      // The first page that is asked for is the one to draw.
      if (!given && resourceType === 'Document') {
        given = true
        give('text/html; charset=utf-8', Buffer.from(html), [{ name: 'Content-Security-Policy', value: POLICY }])
        return
      }
      if (picture) { give(picture.type, picture.data); return }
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
    await page.run(drawAll, false)
    await begins?.(page)
    return page
  } catch (problem) { await page.close().catch(() => undefined); throw problem }
}

export async function draw(browser: Browser, html: string, given: Given = {}): Promise<Drawing> {
  const refused: string[] = []
  let page = await load(browser, html, given, refused), phone = false, faces = ''
  const shoot = async (clip: Region, scale: number, format: Record<string, unknown>) => {
    const left = await page.run(holdLeft, FAR)
    // Told to look beyond its window, Chromium hands the page its settings anew before it draws. Up to version 158 the mouse of
    // `--blink-settings` then takes the place of the finger (crbug.com/581922008), and a phone would be measured with a finger
    // and drawn with a mouse. With `mainFrameClipsContent` off, as in browser.ts, all of a page is painted without being told.
    const { data } = await page.call('Page.captureScreenshot', {
      ...format, captureBeyondViewport: !phone, clip: { x: clip.x + left, y: clip.y, width: filling(clip.width, scale), height: filling(clip.height, scale), scale },
    })
    if (left) await page.run(letGo)
    return Buffer.from(String(data), 'base64')
  }
  const points = async (clip: Region, scale: number) => readPng(await shoot(clip, scale, { format: 'png', optimizeForSpeed: true }))
  const wear = async () => {
    await page.run((text: string) => { document.querySelector('style[data-from="fonts"]')!.textContent = text }, faces)
    // A font is read when words ask for it.
    await page.run(async () => { document.body.getBoundingClientRect(); await document.fonts.ready })
  }
  const lay = async (frame: Frame) => {
    const wasPhone = phone
    phone = isPhone(frame)
    await emulate(page, frame, wasPhone)
    // WORKAROUND: up to Chromium 158 a page does not get its mouse back on a machine that has none (crbug.com/581922008). A new page has one.
    if (wasPhone && !phone && !(await page.run(() => matchMedia('(pointer: fine)').matches))) {
      const old = page
      page = await load(browser, html, given, refused)
      await old.close()
      if (faces) await wear()
      await emulate(page, frame)
    }
    await page.run(rest)
    // Another width can need letters that no earlier one did.
    await page.run(async () => { await document.fonts.ready })
  }
  let whole: Region = { x: 0, y: 0, width: 0, height: 0 }

  return {
    refused,
    run: (work, ...input) => page.run(work, ...input),
    call: (method, params) => page.call(method, params),
    settle: () => page.run(rest),
    pixels: (region = whole, scale = 1) => points(region, scale),
    async wants(frame) { await lay(frame); return page.run(readCuts) },
    carry(rules) { faces = rules; return wear() },
    async see(frame) {
      await lay(frame)
      const read = await page.run(readPage, MARK, LOST, MEANT)
      // What was gone for a moment, to find out what is too wide, moves from its beginning again.
      if (read.spill) await page.run(rest)
      const nodes = await page.run(readNodes, MARK), worn = await page.run(readWorn, MARK, OF, OURS, BEGINS)
      // In the words of `refused`, so that the two can be held against each other.
      const facts: Facts = { ...read, pictures: read.pictures.map(p => ({ ...p, lost: p.lost && asWritten(p.lost) })) }
      whole = { x: 0, y: 0, width: frame.width, height: Math.min(TALLEST, lengthOf(frame, facts.height)) }
      const pixels = (region = whole, scale = HALF) => points(region, scale)
      const painted = async (colour: string, shadows = false) => { await page.run(paintLetters, colour, shadows); return pixels() }
      const shot = await pixels(), counted = tally(shot), palette = patches(counted)
      const own = PHOTOGRAPH.test(html) ? await ownColours(page, shot, pixels) : counted
      const bare = await painted('transparent'), figures: Figured[] = []
      for (const f of facts.figures.filter(f => !f.behind)) {
        const far = figured(f, bare, HALF)
        if (!far) continue
        if (far.strongest >= FAINT) { figures.push(far); continue }
        const x = Math.max(0, f.x - EDGE), y = Math.max(0, f.y - EDGE), width = f.w + 2 * EDGE, height = f.h + 2 * EDGE
        const scale = Math.min(Math.max(f.w, f.h) > ICON ? CLOSE : CLOSER, TALLEST / Math.max(width, height))
        const near = await pixels({ x, y, width, height }, scale)
        figures.push(figured({ ...f, x: f.x - x, y: f.y - y }, near, scale) ?? far)
      }
      const struck: Struck[] = []
      for (const { here, place } of placesOf(strikesIn(facts.lines, bare, HALF))) struck.push(...strengths(here, await pixels(place, CLOSE), place, CLOSE))
      // Over a picture or a gradient no style tells what is around a field.
      const controls = facts.controls.map(c => (c.bounds && !c.bounds.on ? { ...c, bounds: { ...c.bounds, on: groundAround(c.bounds, bare, HALF) ?? null } } : c))
      const loud = loudOn(palette), shade = [...facts.lines, ...facts.typed].some(l => l.cast && l.within) ? await painted('transparent', true) : undefined
      const drawn = { shot, bare, shade, painted: await painted(loud), loud, scale: HALF }
      await page.run(showLetters)
      // Letters that fade in would otherwise be fading when the picture is taken.
      await page.run(settleAll)
      // A poster is seen as a whole. Elsewhere a place has to be a third of the screen across and two thirds down.
      const screen = frame.height * HALF, ends = frame.fixed ? undefined : endOf(shot, screen, screen * CUT_SHORT)
      const room = frame.fixed || ends ? undefined : largestRoom(shot, { width: (frame.width * HALF) / 3, height: (screen * 2) / 3 })
      const lines = facts.lines.map(l => letters(l, drawn)), typed = facts.typed.map(t => letters(t, drawn)), meetings = facts.meetings.filter(m => bothShow(m, facts.lines, drawn))
      const blank = counted.bins.length === 1 && !lines.some(l => l.shown)
      return {
        frame, whole, facts, lines, nodes, worn, prints: prints(await pixels(whole, 1)), tally: own, palette, counts: countsOf(facts, patches(own), frame),
        ends: ends && ends / HALF, room: room && { x: room.x / HALF, y: room.y / HALF, width: room.width / HALF, height: room.height / HALF },
        measured: measure({ facts: { ...facts, controls }, lines, typed, meetings, figures, struck, showsSide: sidesIn(bare, HALF), nodes, frame, blank }),
        unread: unreadOf(facts, lines, worn),
      }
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
