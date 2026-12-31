// Shows a person which tab a Keeper works in: a border around the page, thick at the
// top, from its first command on, an arrow in it where the mouse is, and at the tab the name of
// the task space, which is that of the Keeper. A site sees none of them. The border and
// the arrow are what the developer tools draw over a page, to show the hinge and the camera
// of a phone and to mark an element. The name is a tab group, made by an extension that enters no
// site. It also brings the tabs of one space together.
import { mkdir, realpath, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { type Fields, SdkError, reason } from './errors.ts'
import type { Point } from './pointer.ts'
import type { Protocol } from './protocol.ts'
import type { Space, Tab } from './space.ts'
import { within } from './within.ts'

/** How long a page still counts as worked in when its command has ended. A Keeper thinks before the next one, mostly for less than this. */
const LINGERS_MS = 60_000
/** How long after a command a tab that the page opens is taken for the work of the command, and not of a person. */
const OPENS_MS = 5_000
/** How long a picture waits for the border to go. A page that is busy does not answer. */
const PICTURE_MS = 500
/** How long a tab that closes waits for its name to be taken off. */
const RELEASE_MS = 1_000
/** How long a tab that a page opens may take to come to the front. */
const FRONT_MS = 1_000
/** How long the extension may take to start, and to do what it is asked. */
const EXTENSION_MS = 5_000

const LINE = { r: 255, g: 122, b: 0, a: 1 }
/** The line is two pixels wide, and this is where its middle lies. */
const INSET = 1
/** How thick the border is at the top. */
const BAR = 8
const NOTHING = { r: 0, g: 0, b: 0, a: 0 }
/** Sets the arrow off from a page that is orange itself. */
const EDGE = { r: 255, g: 255, b: 255, a: 1 }
/** The corners of the arrow, right of and below its tip. The mark of an element has four. */
const ARROW = [[0, 0], [28, 11], [13, 13], [11, 28]] as const

type Color = 'orange' | 'grey'
type Send = (method: string, params?: Fields) => Promise<Fields>

/** A tab outside of any group has the group -1. */
interface ChromeTab { id: number; groupId: number; windowId: number }
/** The part of the extension's `chrome` that is used here. */
declare const chrome: {
  tabs: {
    query: (which: { windowType: 'normal' } | { active: true }) => Promise<ChromeTab[]>
    update: (tabId: number, properties: { active: true }) => Promise<unknown>
    group: (options: { tabIds: number[]; groupId?: number; createProperties?: { windowId: number } }) => Promise<number>
    ungroup: (tabIds: number[]) => Promise<void>
    onActivated: { addListener: (heard: (now: { tabId: number; windowId: number }) => void) => void }
    onRemoved: { addListener: (heard: (tabId: number) => void) => void }
  }
  tabGroups: { get: (groupId: number) => Promise<unknown>; update: (groupId: number, properties: { title: string; color: Color }) => Promise<unknown> }
  /** Says which tab has a page of the protocol. */
  debugger: { getTargets: () => Promise<{ id: string; tabId?: number }[]> }
}

/** The worker of the extension keeps these. `fronts` has the tabs of each window, the one that came to the front last first. `made` has the groups of `nameTabs`. */
declare const fronts: Map<number, number[]>, opened: Set<number>, made: Set<number>

// These five run in the extension. They are sent there as text and see nothing of this file.
/**
 * Starts the worker. Chrome's own `lastAccessed` is no help: it is when a tab was last drawn, and the pages of the
 * Keepers are drawn behind the others as well.
 */
function follow(): void {
  const fronts = new Map<number, number[]>()
  Object.assign(globalThis, { fronts, opened: new Set(), made: new Set() })
  const came = ({ tabId, windowId }: { tabId: number; windowId: number }) => { fronts.set(windowId, [tabId, ...(fronts.get(windowId) ?? []).filter(id => id !== tabId)]) }
  chrome.tabs.onActivated.addListener(came)
  chrome.tabs.onRemoved.addListener(tabId => { for (const [windowId, tabs] of fronts) fronts.set(windowId, tabs.filter(id => id !== tabId)) })
  void chrome.tabs.query({ active: true }).then(tabs => { for (const { id, windowId } of tabs) if (!fronts.has(windowId)) came({ tabId: id, windowId }) })
}
async function nameTabs({ pages, group, title, color }: { pages: string[]; group: number | undefined; title: string; color: Color }): Promise<number | undefined> {
  const wanted = new Set((await chrome.debugger.getTargets()).filter(({ id }) => pages.includes(id)).map(({ tabId }) => tabId))
  // A window that a page opened as a popup takes no groups.
  const all = await chrome.tabs.query({ windowType: 'normal' }), tabs = all.filter(({ id }) => wanted.has(id)), [first] = tabs
  if (first === undefined) return group
  // A person may have opened another window, with groups of their own. These stay together, and take a tab out of that one.
  const { windowId } = all.find(({ groupId }) => made.has(groupId)) ?? first
  // A group goes with its last tab.
  const known = group !== undefined && await chrome.tabGroups.get(group).then(() => true, () => false) ? group : undefined
  const tabIds = tabs.filter(({ groupId }) => groupId !== known).map(({ id }) => id)
  const now = known !== undefined && tabIds.length === 0 ? known : await chrome.tabs.group({ tabIds, ...(known === undefined ? { createProperties: { windowId } } : { groupId: known }) })
  made.add(now)
  await chrome.tabGroups.update(now, { title, color })
  return now
}
/** Chrome brings a tab that a page opens to the front. This puts back the one that was there. */
async function putBack({ page, waitMs }: { page: string; waitMs: number }): Promise<void> {
  let tabId: number | undefined
  try {
    for (const until = Date.now() + waitMs; Date.now() < until; await new Promise(resolve => { setTimeout(resolve, 20) })) {
      // The page is told of before it is a tab.
      tabId ??= (await chrome.debugger.getTargets()).find(({ id }) => id === page)?.tabId
      if (tabId === undefined) continue
      // Another one that a script opened at the same time is not what the person saw.
      opened.add(tabId)
      const tabs = [...fronts.values()].find(([front]) => front === tabId)
      if (tabs === undefined) continue
      const before = tabs.find(id => !opened.has(id))
      if (before !== undefined) await chrome.tabs.update(before, { active: true })
      return
    }
  } finally { if (tabId !== undefined) opened.delete(tabId) }
}
async function releaseTabs({ pages }: { pages: string[] }): Promise<void> {
  const closing = new Set((await chrome.debugger.getTargets()).filter(({ id }) => pages.includes(id)).map(({ tabId }) => tabId))
  const tabs = await chrome.tabs.query({ windowType: 'normal' })
  for (const group of new Set(tabs.filter(({ id, groupId }) => closing.has(id) && groupId !== -1).map(({ groupId }) => groupId))) {
    const members = tabs.filter(({ groupId }) => groupId === group).map(({ id }) => id)
    if (members.every(id => closing.has(id))) await chrome.tabs.ungroup(members)
  }
}
async function releaseEveryTab(): Promise<void> {
  const named = (await chrome.tabs.query({ windowType: 'normal' })).filter(({ groupId }) => groupId !== -1)
  if (named.length > 0) await chrome.tabs.ungroup(named.map(({ id }) => id))
}

const WORKER = 'worker.js'
const EXTENSION = {
  'manifest.json': JSON.stringify({ manifest_version: 3, name: 'masc', version: '1', description: 'Shows at a tab which Keeper has it.', permissions: ['tabGroups', 'debugger'], background: { service_worker: WORKER } }),
  [WORKER]: `// masc-browser sends its work here.\n(${follow.toString()})()\n`,
}

interface Scale {
  /** How far a person has zoomed the page. */
  zoom: number
  /** The pixels of the screen in one of the window. */
  dense: number
}

/** Draws the line along the edge of what the page shows, and says in what scale that is. */
async function draw(send: Send): Promise<Scale> {
  const { layoutViewport: { clientWidth, clientHeight }, cssLayoutViewport, cssVisualViewport: { zoom = 1 } } = await send('Page.getLayoutMetrics') as unknown as
    Record<'layoutViewport' | 'cssLayoutViewport', { clientWidth: number; clientHeight: number }> & { cssVisualViewport: { zoom?: number } }
  const dense = clientWidth / (cssLayoutViewport.clientWidth * zoom)
  const [width, height] = [clientWidth, clientHeight].map(size => Math.round(size / dense) - 2 * INSET) as [number, number]
  await send('DOM.enable')
  await send('Overlay.enable')
  await send('Overlay.setShowHinge', { hingeConfig: { rect: { x: INSET, y: INSET, width, height }, contentColor: NOTHING, outlineColor: LINE } })
  // A Chrome that does not know this one has the thin border alone.
  await send('Overlay.setShowDisplayCutout', { displayCutoutConfig: { shape: 'rectangle', rect: { x: 0, y: 0, width: width + 2 * INSET, height: BAR }, contentColor: LINE } }).catch(() => undefined)
  return { zoom, dense }
}
async function erase(send: Send): Promise<void> {
  await send('Overlay.setShowDisplayCutout').catch(() => undefined)
  await send('Overlay.setShowHinge')
}

/** Puts the tip of the arrow at a point of the page. */
async function mark(send: Send, mouse: Point, { zoom, dense }: Scale): Promise<void> {
  // WORKAROUND: Chrome multiplies what it is given by `dense` twice (crbug.com/437807128), so it is divided by it
  // once here. To be removed when Chrome does it once; the contract test then misses the arrow on a dense screen.
  await send('Overlay.highlightQuad', { quad: ARROW.flatMap(([right, down]) => [mouse.x * zoom + right, mouse.y * zoom + down].map(place => place / dense)), color: LINE, outlineColor: EDGE })
}

/** What is shown of one tab. */
interface Sign {
  /** The scripts whose command works in it. */
  readonly hands: Set<object>
  /** Runs while it still counts as worked in after the last of them. */
  lingers: NodeJS.Timeout | undefined
  /** When the last of them ended, on the clock of this process. */
  left: number
  /** The pictures that are being taken of it, each with the script that asked for it. */
  readonly pictures: Set<{ script: object }>
  /** Whether it has a border now. It is not known when the page has moved on or has another size. */
  drawn: boolean | undefined
  /** The scale of the page when the border was drawn. Another zoom is another size. */
  scale: Scale
  /** Where it has the arrow now. It is not known when the border is not. */
  marked: Point | undefined
  /** One thing after the other is done to the border and the arrow. */
  turn: Promise<void>
  /** The name and the colour that it was given last. */
  tag: string | undefined
}

export class Signs {
  readonly #protocol: Protocol
  readonly #folder: string
  readonly #mouseIn: (tab: Tab) => Point | undefined
  readonly #signs = new WeakMap<Tab, Sign>()
  /** The tab group of each space. */
  readonly #groups = new WeakMap<Space, number>()
  /** The extension is asked for one thing after the other. */
  #naming: Promise<void> = Promise.resolve()
  /** The session of its worker. */
  #extension: Promise<string | undefined> | undefined

  /** The extension is put into this folder. */
  constructor(protocol: Protocol, folder: string, mouseIn: (tab: Tab) => Point | undefined) { this.#protocol = protocol; this.#folder = folder; this.#mouseIn = mouseIn }

  #of(tab: Tab): Sign {
    const known = this.#signs.get(tab)
    if (known) return known
    const sign: Sign = { hands: new Set(), lingers: undefined, left: -Infinity, pictures: new Set(), drawn: false, scale: { zoom: 1, dense: 1 }, marked: undefined, turn: Promise.resolve(), tag: undefined }
    this.#signs.set(tab, sign)
    return sign
  }
  #worked(tab: Tab): boolean {
    const { hands, lingers } = this.#of(tab)
    return tab.space?.ownership === 'agent' && (hands.size > 0 || lingers !== undefined)
  }

  /** A script does something in the page. */
  works(tab: Tab, script: object): void {
    const sign = this.#of(tab)
    if (sign.hands.has(script)) return
    sign.hands.add(script)
    clearTimeout(sign.lingers)
    sign.lingers = undefined
    this.#show(tab)
  }
  /** The command of a script has ended, or the script with it. */
  leaves(script: object, tabs: Iterable<Tab>): void {
    for (const tab of tabs) {
      const sign = this.#of(tab)
      // The browser owes a script that is gone no answer.
      for (const picture of sign.pictures) if (picture.script === script) this.#taken(tab, picture)
      if (!sign.hands.delete(script) || sign.hands.size > 0) continue
      sign.left = performance.now()
      sign.lingers = setTimeout(() => { sign.lingers = undefined; this.#show(tab) }, LINGERS_MS).unref()
    }
  }
  /** A page opened a tab. If a script made it do so, the person goes on seeing what they saw. */
  async opened(tab: Tab, opener: Tab): Promise<void> {
    const { hands, left } = this.#of(opener)
    if (this.#worked(opener) && (hands.size > 0 || performance.now() - left < OPENS_MS)) await this.#ask(putBack, { page: tab.targetId, waitMs: FRONT_MS }).catch((error: unknown) => { console.error(`a new tab stays in front: ${reason(error)}`) })
  }
  /** Its name, its tabs or who has it may be others now. */
  changed(space: Space): void {
    for (const tab of space.tabs) void this.#border(tab)
    this.#name(space)
  }
  /** The page is another one or has another size, which takes the border away or leaves it where the edge was. */
  moved(tab: Tab): void {
    const sign = this.#of(tab)
    sign.turn = sign.turn.then(() => { if (sign.drawn) sign.drawn = undefined })
    void this.#border(tab)
  }
  /** The mouse is somewhere else in the page, or has left it. */
  pointed(tab: Tab): void { void this.#border(tab) }
  /** Takes the border and the arrow away for a picture, until the picture is said to be taken. */
  async bare(tab: Tab, script: object): Promise<() => void> {
    const picture = { script }
    this.#of(tab).pictures.add(picture)
    await within(PICTURE_MS, this.#border(tab), () => undefined)
    return () => { this.#taken(tab, picture) }
  }
  #taken(tab: Tab, picture: { script: object }): void { if (this.#of(tab).pictures.delete(picture)) void this.#border(tab) }
  /** Takes the name off the tabs that are the last of theirs. Chrome keeps a named group that closes, and offers it to the person from then on. */
  async release(tabs: Tab[]): Promise<void> {
    if (this.#extension === undefined || tabs.length === 0) return
    await within(RELEASE_MS, this.#next(() => this.#ask(releaseTabs, { pages: tabs.map(({ targetId }) => targetId) }).then(() => undefined)), () => undefined)
  }
  /** Leaves nothing of this in the profile, which a person also opens in an ordinary window. That is also what a browser left that did not come to this. */
  async end(): Promise<void> {
    const folder = await realpath(this.#folder).catch(() => undefined)
    if (folder === undefined) return
    await within(RELEASE_MS, this.#next(async () => {
      if (this.#extension) await this.#ask(releaseEveryTab, {})
      const { extensions } = await this.#protocol.send('Extensions.getExtensions') as unknown as { extensions: { id: string; path: string }[] }
      for (const { id, path } of extensions) if (path === folder) await this.#protocol.send('Extensions.uninstall', { id })
    }), () => undefined)
  }

  #show(tab: Tab): void { void this.#border(tab); if (tab.space) this.#name(tab.space) }

  #border(tab: Tab): Promise<void> {
    const sign = this.#of(tab)
    return sign.turn = sign.turn.then(async () => {
      const wanted = this.#worked(tab) && sign.pictures.size === 0, mouse = wanted ? this.#mouseIn(tab) : undefined
      // Chrome leaves an arrow that is taken away on the screen until something else is drawn.
      const anew = wanted !== sign.drawn || (mouse === undefined && sign.marked !== undefined)
      if (!anew && mouse === sign.marked) return
      const sessionId = await tab.watched
      if (sessionId === undefined) return
      const send: Send = (method, params) => this.#protocol.send(method, params, sessionId)
      if (mouse === undefined && sign.marked !== undefined) await send('Overlay.hideHighlight')
      if (anew) {
        if (wanted) sign.scale = await draw(send); else await erase(send)
        sign.drawn = wanted
      }
      if (mouse !== undefined) await mark(send, mouse, sign.scale)
      sign.marked = mouse
      // A page that closes or moves on meanwhile has neither, and the next change draws them.
    }).catch(() => undefined)
  }

  #next(work: () => Promise<void>): Promise<void> {
    return this.#naming = this.#naming.then(work).catch((error: unknown) => { console.error(`a tab does not show its name: ${reason(error)}`) })
  }
  #name(space: Space): void {
    void this.#next(async () => {
      const color: Color = [...space.tabs].some(tab => this.#worked(tab)) ? 'orange' : 'grey', tag = JSON.stringify([space.name, color])
      const others = [...space.tabs].filter(tab => !tab.closing && this.#of(tab).tag !== tag)
      if (others.length === 0) return
      for (const tab of others) this.#of(tab).tag = tag
      const group = await this.#ask(nameTabs, { pages: others.map(({ targetId }) => targetId), group: this.#groups.get(space), title: space.name, color })
      if (group !== undefined) this.#groups.set(space, group)
    })
  }
  async #ask<A, T>(work: (argument: A) => Promise<T>, argument: A): Promise<T | undefined> {
    const sessionId = await (this.#extension ??= this.#load())
    if (sessionId === undefined) return undefined
    const { exceptionDetails, result } = await within(EXTENSION_MS, this.#protocol.send('Runtime.evaluate', { expression: `(${work.toString()})(${JSON.stringify(argument)})`, awaitPromise: true, returnByValue: true }, sessionId),
      () => { throw new SdkError(`the extension did not answer within ${EXTENSION_MS}ms`) }) as { exceptionDetails?: { text: string; exception?: { description?: string } }; result?: { value?: T } }
    if (exceptionDetails) throw new SdkError(exceptionDetails.exception?.description ?? exceptionDetails.text)
    return result?.value
  }
  /** Starts the extension. Without it the pages have a border and no names, which is said once. */
  async #load(): Promise<string | undefined> {
    try {
      await mkdir(this.#folder, { recursive: true, mode: 0o700 })
      for (const [file, text] of Object.entries(EXTENSION)) await writeFile(join(this.#folder, file), text)
      const id = String((await this.#protocol.send('Extensions.loadUnpacked', { path: this.#folder }))['id'])
      for (const until = Date.now() + EXTENSION_MS; Date.now() < until; await delay(50)) {
        // Its worker goes on for as long as this session is there.
        const sessionId = await this.#ready(`chrome-extension://${id}/${WORKER}`).catch(() => undefined)
        if (sessionId !== undefined) return sessionId
      }
      throw new SdkError(`its worker did not start within ${EXTENSION_MS}ms`)
    } catch (error) {
      console.error(`the tabs show no names, because the extension for them did not start: ${reason(error)}`)
      return undefined
    }
  }
  async #ready(url: string): Promise<string | undefined> {
    const { targetInfos } = await this.#protocol.send('Target.getTargets') as unknown as { targetInfos: { targetId: string; type: string; url: string }[] }
    const worker = targetInfos.find(target => target.type === 'service_worker' && target.url === url)
    if (worker === undefined) return undefined
    const sessionId = await this.#protocol.watch(worker.targetId, () => undefined)
    const { result } = await this.#protocol.send('Runtime.evaluate', { expression: 'globalThis.chrome?.tabGroups !== undefined' }, sessionId) as { result?: { value?: boolean } }
    if (result?.value) return sessionId
    await this.#protocol.send('Target.detachFromTarget', { sessionId })
    return undefined
  }
}
