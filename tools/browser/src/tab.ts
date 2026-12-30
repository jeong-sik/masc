// One tab of the browser and what the contract keeps about it: the dialog
// that blocks it, the protocol events nobody has read yet, and its popups.
import { setTimeout as delay } from 'node:timers/promises'
import type { Browser, CDPSession, Dialog, Page } from 'playwright-core'
import { type Fields, type Json, SdkError } from './errors.ts'
import type { Space } from './space.ts'

export type Opener = 'agent' | 'unknown'
/** masc reads a full buffer as one that may have lost its oldest events (`ego_buffer_events` in lib/browser_ego_page_events.ml). */
const KEPT_EVENTS = 10_000
/** How long the first window may take to show something. */
const FIRST_FRAME_MS = 10_000

// Chromium starts the process that draws with its first window. On a machine
// that has not run it lately that takes seconds, and no page has a frame before
// it. A click waits for its element to stand still from one frame to the next.
const drawn = (tab: Tab): Promise<unknown> =>
  Promise.race([tab.page.evaluate(() => new Promise<void>(done => { requestAnimationFrame(() => { done() }) })), delay(FIRST_FRAME_MS, undefined, { ref: false })]).catch(() => undefined)

export class Tab {
  readonly page: Page
  readonly cdp: CDPSession
  readonly targetId: string
  space: Space | undefined
  label: string | undefined
  openedBy: Opener = 'unknown'
  /** The page that a tab opened again is still on its way to. */
  returning: string | undefined
  readonly popups: Tab[] = []
  choosing = false
  #dialog: { handle: Dialog; shown: Fields } | undefined
  #events: { method: string; params: Json; sessionId: string }[] = []
  readonly #blocked = new Set<(shown: Fields) => void>()

  constructor(page: Page, cdp: CDPSession, targetId: string) {
    this.page = page
    this.cdp = cdp
    this.targetId = targetId
    cdp.on('event', ({ method, params }) => {
      this.#events.push({ method, params: (params ?? {}) as Json, sessionId: targetId })
      if (this.#events.length > KEPT_EVENTS) this.#events.shift()
      // A person can answer a dialog in the window as well.
      if (method === 'Page.javascriptDialogClosed') this.#dialog = undefined
    })
  }

  static async attach(page: Page): Promise<Tab> {
    const cdp = await page.context().newCDPSession(page)
    const { targetInfo } = await cdp.send('Target.getTargetInfo')
    const tab = new Tab(page, cdp, targetInfo.targetId)
    await Promise.all([cdp.send('Page.enable'), cdp.send('Network.enable')])
    return tab
  }

  get dialog(): Fields | undefined { return this.#dialog?.shown }

  opened(dialog: Dialog): void {
    const shown: Fields = { type: dialog.type(), message: dialog.message(), defaultPrompt: dialog.defaultValue(), url: this.page.url() }
    this.#dialog = { handle: dialog, shown }
    for (const tell of [...this.#blocked]) tell(shown)
  }

  /** Whether there was a dialog to answer. */
  async answer(accept: boolean, text?: string): Promise<boolean> {
    const open = this.#dialog
    if (open === undefined) return false
    this.#dialog = undefined
    await (accept ? open.handle.accept(text) : open.handle.dismiss())
    return true
  }

  drain(): Json[] {
    const events = this.#events
    this.#events = []
    return events as unknown as Json[]
  }

  /**
   * Waits for the work or for a dialog, whichever comes first. A dialog stops
   * the page, so work that it interrupts would not come back before its answer.
   */
  async untilDialog<T>(work: () => Promise<T>): Promise<{ value: T } | { dialog: Fields }> {
    let tell: ((shown: Fields) => void) | undefined
    const stopped = new Promise<{ dialog: Fields }>(resolve => { tell = dialog => { resolve({ dialog }) } })
    if (tell) this.#blocked.add(tell)
    try {
      const working = work().then(value => ({ value }))
      working.catch(() => undefined)
      return await Promise.race([working, stopped])
    } finally { if (tell) this.#blocked.delete(tell) }
  }

  #interrupted(method: string, dialog: Fields): SdkError {
    return new SdkError(`${method} was interrupted by a JavaScript ${String(dialog['type'])} dialog; answer it first`,
      { code: 'EGO_PAGE_DIALOG_OPENED', method, sessionId: this.targetId, dialog }, 'DialogOpenedError')
  }
  /** Refuses work that would wait for a page whose dialog has no answer yet. */
  free(method: string): void { if (this.dialog) throw this.#interrupted(method, this.dialog) }

  /** `untilDialog` for work that has no answer to give once a dialog is open. */
  async unblocked<T>(method: string, work: () => Promise<T>): Promise<T> {
    this.free(method)
    const done = await this.untilDialog(work)
    if ('dialog' in done) throw this.#interrupted(method, done.dialog)
    return done.value
  }
}

/** The tabs of one browser. A tab is known here once its protocol session is there. */
export class Tabs {
  readonly #tabs = new Map<Page, Promise<Tab>>()
  readonly #made = new Map<string, Space>()
  readonly #making = new Set<Promise<unknown>>()
  readonly #waiting = new Map<string, Set<(tab: Tab | undefined) => void>>()
  readonly root: CDPSession
  readonly #placed: (tab: Tab) => void
  readonly #left: (tab: Tab) => void
  #firstFrame: Promise<unknown> | undefined

  private constructor(root: CDPSession, placed: (tab: Tab) => void, left: (tab: Tab) => void) {
    this.root = root
    this.#placed = placed
    this.#left = left
  }

  static async of(browser: Browser, placed: (tab: Tab) => void, left: (tab: Tab) => void): Promise<Tabs> {
    const tabs = new Tabs(await browser.newBrowserCDPSession(), placed, left)
    const context = browser.contexts()[0]
    if (context === undefined) throw new SdkError('the browser has no profile open')
    tabs.root.on('Target.targetDestroyed', ({ targetId }) => { tabs.#arrived(targetId, undefined) })
    await tabs.root.send('Target.setDiscoverTargets', { discover: true })
    context.on('page', page => { void tabs.of(page).catch(() => undefined) })
    await Promise.all(context.pages().map(page => tabs.of(page).catch(() => undefined)))
    return tabs
  }

  of(page: Page): Promise<Tab> {
    const known = this.#tabs.get(page)
    if (known) return known
    const early: Dialog[] = []
    let ready: Tab | undefined
    // A page without this listener has its dialogs dismissed by Playwright, before anyone could answer.
    page.on('dialog', dialog => { if (ready) ready.opened(dialog); else early.push(dialog) })
    const attached = (async () => {
      const tab = await Tab.attach(page)
      await this.#place(tab)
      ready = tab
      for (const dialog of early) tab.opened(dialog)
      this.#arrived(tab.targetId, tab)
      return tab
    })()
    this.#tabs.set(page, attached)
    page.once('close', () => { this.#tabs.delete(page); void attached.then(tab => { this.#left(tab) }, () => undefined) })
    return attached
  }

  async #place(tab: Tab): Promise<void> {
    await Promise.allSettled([...this.#making])
    const made = this.#made.get(tab.targetId)
    const opener = made ? null : await tab.page.opener()
    if (made) { this.#made.delete(tab.targetId); tab.space = made; tab.openedBy = 'agent' }
    else if (opener) {
      const from = await this.of(opener)
      tab.space = from.space
      // What a person opens while they have the space is theirs.
      tab.openedBy = from.space?.ownership === 'agent' && from.label !== undefined ? 'agent' : 'unknown'
      from.popups.push(tab)
    } else tab.space = await this.#sharing(tab)
    this.#placed(tab)
  }

  /** The space whose window a person opened this tab in. */
  async #sharing(tab: Tab): Promise<Space | undefined> {
    const windowOf = (targetId: string) => this.root.send('Browser.getWindowForTarget', { targetId }).then(found => found.windowId, () => undefined)
    const here = await windowOf(tab.targetId)
    if (here === undefined) return undefined
    for (const attached of [...this.#tabs.values()]) {
      const other = await Promise.race([attached.catch(() => undefined), Promise.resolve(undefined)])
      if (other?.space && await windowOf(other.targetId) === here) return other.space
    }
    return undefined
  }

  /** The tab of a target, or nothing when the target ended before it became one. */
  async byTarget(targetId: string): Promise<Tab | undefined> {
    // Listening starts before looking, so a tab that arrives in between is heard.
    const arriving = Promise.withResolvers<Tab | undefined>()
    const listeners = this.#waiting.get(targetId) ?? new Set()
    this.#waiting.set(targetId, listeners.add(arriving.resolve))
    try {
      const { targetInfos } = await this.root.send('Target.getTargets')
      if (!targetInfos.some(info => info.targetId === targetId)) return undefined
      const known = (async () => {
        const tabs = await Promise.all([...this.#tabs.values()].map(attached => attached.catch(() => undefined)))
        return tabs.find(tab => tab?.targetId === targetId) ?? arriving.promise
      })()
      return await Promise.race([arriving.promise, known])
    } finally {
      listeners.delete(arriving.resolve)
      if (listeners.size === 0) this.#waiting.delete(targetId)
    }
  }

  #arrived(targetId: string, tab: Tab | undefined): void { for (const tell of [...this.#waiting.get(targetId) ?? []]) tell(tab) }

  /** Every page of a space has a window, so that showing one to a person does not hide what another keeper reads. */
  async open(space: Space): Promise<Tab> {
    const making = this.root.send('Target.createTarget', { url: 'about:blank', newWindow: true, background: true })
      .then(({ targetId }) => { this.#made.set(targetId, space); return targetId })
    this.#making.add(making)
    const targetId = await making.finally(() => this.#making.delete(making))
    const tab = await this.byTarget(targetId)
    if (tab === undefined) throw new SdkError('the new tab closed before it could be used')
    await (this.#firstFrame ??= drawn(tab))
    return tab
  }

  /** The popups that a tab has opened by now. One that turned into a download is gone and not among them. */
  async popupsOf(tab: Tab, from: number): Promise<Tab[]> {
    const { targetInfos } = await this.root.send('Target.getTargets')
    const theirs = targetInfos.filter(info => info.type === 'page' && info.openerId === tab.targetId)
    await Promise.all(theirs.map(info => this.byTarget(info.targetId)))
    return tab.popups.slice(from).filter(popup => !popup.page.isClosed())
  }
}
