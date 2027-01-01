// The process that holds the browser. Scripts come and go, and each has its
// own connection; the browser, its spaces and its sign-ins stay. To the ego SDK
// in a script this is what the browser of ego lite is: it answers the calls of
// `globalThis.ego` (docs/native-bindings-api.md of citrolabs/ego-lite) and
// carries the script's protocol messages. Its own session in a page hears of
// dialogs, because one can stay open after the script that caused it has ended,
// and draws the border that shows a person that a Keeper works there.
import { createHash, randomUUID } from 'node:crypto'
import { EventEmitter } from 'node:events'
import { chmod, mkdir, readFile, readdir, rename, rm, writeFile } from 'node:fs/promises'
import { type Server, type Socket, createServer } from 'node:net'
import { platform } from 'node:os'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { type Running, startChromium } from './chromium.ts'
import { type Fields, type Json, SdkError, reason, toWire } from './errors.ts'
import { FOCUS_MS, TabFocus } from './focus.ts'
import { type Home, findChromium, hasScreen } from './place.ts'
import { type Point, approach } from './pointer.ts'
import type { Channel, Message } from './protocol.ts'
import { Signs } from './signs.ts'
import { type Options, snapshot } from './snapshot.ts'
import { type Ownership, PROFILE, Space, type Stored, type Tab, stored } from './space.ts'
import { type Asked, type Told, lines } from './wire.ts'
import { within } from './within.ts'

// How long the browser has to outlive a closed tab for the tab to count as closed.
const OUTLIVED_MS = 2_000
// How long the browser may take to close a page, or to write its profile down and end.
const END_MS = 10_000
/** How long the first window may take to show something. */
const FIRST_FRAME_MS = 10_000
/** Less than the SDK waits for an answer of the browser, so that the reason reaches it. */
const SNAPSHOT_MS = 14_000
/** The protocol's number for a message that was not carried out. */
const REFUSED = -32000
const BLANK = 'about:blank'

/** One script's process: the space it works in, whether it rests between two commands, and its way to the browser. */
interface Caller { space: number | undefined; resting: boolean; channel: Channel | undefined; tell: (told: Told) => void }

/** The file that this process runs. An install puts another one in its place. */
interface Program { replaced: () => Promise<boolean> }
async function program(): Promise<Program> {
  const [, file = ''] = process.argv
  const read = () => readFile(file).then(bytes => createHash('sha256').update(bytes).digest('hex'), () => undefined)
  const own = await read()
  // One that was removed leaves nothing to start instead.
  return { replaced: async () => { const now = await read(); return now !== undefined && now !== own } }
}

export class Host {
  readonly #spaces = new Map<number, Space>()
  readonly #tabs = new Map<string, Tab>()
  readonly #destroyed = new Map<Tab, () => void>()
  /** Different scripts can work in one space at the same time. */
  readonly #changing = new Map<Space, number>()
  readonly #closing = new Set<Space>()
  readonly #passing = new Set<Space>()
  readonly #callers = new Set<Caller>()
  /** Where the mouse was last, by the page or the frame of another site that it was in. */
  readonly #mouse = new Map<string, Point>()
  /** Says the page in which a dialog opens. */
  readonly #dialogs = new EventEmitter()
  /** The page that a download of another tab belongs to. */
  readonly #downloads = new Map<string, string>()
  readonly #program: Program
  readonly #running: Running
  readonly #place: Home
  readonly #headless: boolean
  /** What a person sees of who works where. Without a window there is nobody to see it. */
  readonly #signs: Signs | undefined
  #nextSpace = 1
  /** Tells this count of spaces from another one: where the file of the spaces is made anew, the numbers begin at 1 again. */
  #numbering: string = randomUUID()
  #saving: Promise<void> = Promise.resolve()
  #held = true
  #ending: Promise<undefined> | undefined
  #firstFrame: Promise<unknown> | undefined
  #opening: Promise<Fields> = Promise.resolve({})

  private constructor(running: Running, place: Home, headless: boolean, program: Program) {
    this.#running = running; this.#place = place; this.#headless = headless; this.#program = program
    this.#signs = headless ? undefined : new Signs(running.protocol, place.extension, ({ targetId }) => this.#mouse.get(targetId))
  }
  get #protocol() { return this.#running.protocol }

  static async start(running: Running, place: Home, headless: boolean, program: Program): Promise<Host> {
    const host = new Host(running, place, headless, program)
    host.#protocol.hear((method, params) => { host.#heard(method, params) })
    await host.#protocol.send('Target.setDiscoverTargets', { discover: true })
    await host.#protocol.send('Browser.setDownloadBehavior', { behavior: 'default', eventsEnabled: true })
    await host.#restore()
    host.#held = false
    host.#save()
    return host
  }

  #heard(method: string, params: Fields): void {
    const info = params['targetInfo'] as { targetId: string; type: string; url: string; title: string; openerId?: string } | undefined
    if (method === 'Target.targetCreated' && info?.type === 'page') {
      const tab: Tab = { targetId: info.targetId, opener: info.openerId, space: undefined, url: info.url, title: info.title, returning: undefined, used: false, spare: false, closing: false, focus: new TabFocus(), watched: Promise.resolve(undefined), dialog: undefined, kept: undefined }
      this.#tabs.set(tab.targetId, tab)
      tab.watched = this.#watch(tab).catch(() => undefined)
      const opener = info.openerId === undefined ? undefined : this.#tabs.get(info.openerId)
      if (opener) { opener.space?.join(tab); this.#save(); void this.#signs?.opened(tab, opener) }
      // One that this process opens is given its space there.
      else void this.#sharing(tab).then(space => { if (space && !tab.space && this.#tabs.has(tab.targetId)) { space.join(tab); this.#save() } }, () => undefined)
    } else if (method === 'Target.targetInfoChanged' && info) {
      const tab = this.#tabs.get(info.targetId)
      if (tab === undefined) return
      const moved = tab.url !== info.url
      tab.url = info.url
      tab.title = info.title
      if (/^https?:/.test(info.url)) tab.returning = undefined
      if (moved) this.#save()
    } else if (method === 'Target.targetDestroyed') {
      this.#mouse.delete(String(params['targetId']))
      const tab = this.#tabs.get(String(params['targetId']))
      if (tab === undefined) return
      this.#tabs.delete(tab.targetId)
      tab.space?.leave(tab)
      this.#destroyed.get(tab)?.()
      // The SDK leaves an empty tab when a script closes the last page.
      const [last, ...more] = tab.space?.tabs ?? []
      if (!tab.spare && last && more.length === 0 && !last.used && last.url === BLANK && !last.returning) last.spare = true
      // A browser that ends closes its tabs one by one first. They are what the
      // next one opens again, so a tab that no script closed is written down
      // once the browser has outlived it.
      if (tab.closing) this.#save(); else setTimeout(() => { this.#save() }, OUTLIVED_MS).unref()
    } else if (method === 'Browser.downloadWillBegin') {
      // Chromium tells the tab that a link opened for its download, and closes
      // that tab. The script waits at the page that it pressed.
      const opener = this.#tabs.get(String(params['frameId']))?.opener
      if (opener === undefined) return
      this.#downloads.set(String(params['guid']), opener)
      this.#tell(opener, 'Page.downloadWillBegin', params)
    } else if (method === 'Browser.downloadProgress') {
      const guid = String(params['guid']), opener = this.#downloads.get(guid)
      if (opener === undefined) return
      if (params['state'] !== 'inProgress') this.#downloads.delete(guid)
      this.#tell(opener, 'Page.downloadProgress', params)
    }
  }

  async #watch(tab: Tab): Promise<string> {
    const sessionId = await this.#protocol.watch(tab.targetId, ({ method, params, sessionId }) => {
      if (method === 'Fetch.requestPaused') this.#asksFor(tab, params ?? {}, sessionId)
      if (method === 'Page.javascriptDialogOpening') { tab.dialog = params ?? {}; this.#dialogs.emit(tab.targetId) }
      if (method === 'Page.javascriptDialogClosed') tab.dialog = undefined
      if (method === 'Page.frameResized' || method === 'Page.loadEventFired' || (method === 'Page.frameNavigated' && (params?.['frame'] as Fields | undefined)?.['parentId'] === undefined)) this.#signs?.moved(tab)
    })
    // In force once the browser has read it, which is before anything that is sent later.
    void this.#protocol.send('Page.enable', {}, sessionId).catch(() => undefined)
    return sessionId
  }

  /** Keeps a tab to documents of these hosts. */
  async #keep(tab: Tab, hosts: ReadonlySet<string>): Promise<void> {
    const sessionId = await tab.watched
    if (sessionId === undefined) throw new SdkError('the tab closed before it could be kept to its hosts', 'EGO_WEB_CONTENTS_UNAVAILABLE')
    tab.kept = { hosts, left: undefined }
    // A site's worker, left there by an earlier visit, would answer for its site and ask for what it likes.
    await this.#protocol.send('Network.enable', {}, sessionId)
    await this.#protocol.send('Network.setBypassServiceWorker', { bypass: true }, sessionId)
    // A page that is drawn ahead would come forward as another frame than the tab's first.
    await this.#protocol.send('Page.setPrerenderingAllowed', { isAllowed: false }, sessionId)
    // Every step of a redirect stops here too, before it is sent.
    await this.#protocol.send('Fetch.enable', { patterns: [{ urlPattern: '*', resourceType: 'Document' }] }, sessionId)
  }
  /** A tab that is kept to some hosts asks for a document. One for a frame in the page goes out: what a site shows in a frame is its own page's business, as its pictures are. */
  #asksFor(tab: Tab, { requestId, frameId, request }: Fields, sessionId: string | undefined): void {
    let refused = false
    if (tab.kept && frameId === tab.targetId) {
      const host = new URL(String((request as Fields)['url'])).hostname.replace(/\.$/, '')
      refused = !tab.kept.hosts.has(host)
      tab.kept.left = refused ? host : undefined
    }
    const answer = refused ? this.#protocol.send('Fetch.failRequest', { requestId, errorReason: 'BlockedByClient' }, sessionId) : this.#protocol.send('Fetch.continueRequest', { requestId }, sessionId)
    // The page can have given it up meanwhile.
    answer.catch(() => undefined)
  }

  /** Tells the scripts that work in a page of something that happened beside it. */
  #tell(targetId: string, method: string, params: Fields): void { for (const { channel } of this.#callers) channel?.happened(targetId, { method, params }) }

  /** The titles as they are now. Chromium tells of a page as it opens, and not again when its title is read. */
  async #titles(): Promise<void> {
    const { targetInfos } = await this.#protocol.send('Target.getTargets') as { targetInfos?: { targetId: string; title: string }[] }
    for (const { targetId, title } of targetInfos ?? []) { const tab = this.#tabs.get(targetId); if (tab) tab.title = title }
  }

  #windowOf(tab: Tab): Promise<Json | undefined> { return this.#protocol.send('Browser.getWindowForTarget', { targetId: tab.targetId }).then(found => found['windowId'], () => undefined) }
  /** The space that a person has in hand in the window they opened this tab in. With two there it is not known which one the tab is for. */
  async #sharing(tab: Tab): Promise<Space | undefined> {
    const here = await this.#windowOf(tab), there: Space[] = []
    if (here === undefined) return undefined
    for (const space of [...this.#spaces.values()].filter(({ ownership }) => ownership === 'agentDelegatedToUser'))
      if ((await Promise.all([...space.tabs].map(other => this.#windowOf(other)))).includes(here)) there.push(space)
    const [space, ...more] = there
    // They may have given it back meanwhile.
    return more.length === 0 && space?.ownership === 'agentDelegatedToUser' ? space : undefined
  }
  #save(): Promise<void> | undefined {
    if (this.#held) return
    // What is to be written down is also what the window shows.
    for (const space of this.#spaces.values()) {
      for (const tab of space.tabs) tab.focus.set(space.ownership === 'agent', tab.watched, this.#protocol)
      this.#signs?.changed(space)
    }
    const written = this.#saving.then(async () => {
      const draft = `${this.#place.spaces}.new`
      await writeFile(draft, JSON.stringify({ numbering: this.#numbering, nextSpace: this.#nextSpace, spaces: [...this.#spaces.values()].map(stored) }), { mode: 0o600 })
      await rename(draft, this.#place.spaces)
    })
    this.#saving = written.catch((error: unknown) => { console.error(`the spaces were not saved: ${reason(error)}`) })
    return written
  }
  /** Nothing is written down after this. */
  async settled(): Promise<void> { this.#held = true; await this.#saving }

  /** Opens the spaces again that were there when the browser last ended. */
  async #restore(): Promise<void> {
    const text = await readFile(this.#place.spaces, 'utf8').catch((error: NodeJS.ErrnoException) => { if (error.code === 'ENOENT') return undefined; throw error })
    if (text === undefined) return
    const { numbering = this.#numbering, nextSpace, spaces } = JSON.parse(text) as { numbering?: string; nextSpace: number; spaces: Stored[] }
    this.#numbering = numbering
    this.#nextSpace = nextSpace
    const again: [string, string][] = []
    for (const { id, name, ownership, pages } of spaces) {
      const space = new Space(id, name, ownership)
      this.#spaces.set(id, space)
      for (const { targetId, url } of pages) {
        if (!/^https?:/.test(url)) continue
        const tab = await this.#open(space, url)
        tab.returning = url
        again.push([targetId, tab.targetId])
      }
    }
    // The SDK knows a page by the browser's name for its tab, and that is a new one now.
    if (again.length > 0) for (const file of await readdir(this.#place.ledger).catch(() => [])) {
      if (!/^space-.*\.json$/.test(file)) continue
      const path = join(this.#place.ledger, file), before = await readFile(path, 'utf8')
      const after = again.reduce((ledger, [old, now]) => ledger.replaceAll(old, now), before)
      if (after !== before) await writeFile(path, after)
    }
  }

  /** The pages of all spaces are tabs of one window. Chrome puts a new tab into the window that was used last, and the name of its space brings it to the others (signs.ts). */
  async #open(space: Space, url: string): Promise<Tab> {
    const create = () => this.#protocol.send('Target.createTarget', { url, background: true, ...(this.#tabs.size === 0 ? { newWindow: true } : {}) })
    // While there is no window, one after the other, or the first two would each open one.
    const { targetId } = await (this.#tabs.size > 0 ? create() : this.#opening = this.#opening.then(create, create))
    // The browser tells of a new tab before it answers.
    const tab = this.#tabs.get(String(targetId))
    if (tab === undefined) throw new SdkError('the new tab closed before it could be used', 'EGO_WEB_CONTENTS_UNAVAILABLE')
    if (tab.space !== space) { tab.space?.leave(tab); space.join(tab) }
    await tab.watched
    // Chromium starts the process that draws with its first window. On a machine
    // that has not run it lately that takes seconds, and no page has a frame before
    // it. A click waits for its element to stand still from one frame to the next.
    await (this.#firstFrame ??= within(FIRST_FRAME_MS, this.#ask(tab, 'new Promise(done => { requestAnimationFrame(() => { done(true) }) })'), () => undefined).catch(() => undefined))
    this.#save()
    return tab
  }
  #ask(tab: Tab, expression: string): Promise<Json | undefined> {
    return this.#protocol.within(tab.targetId, async send => ((await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }))['result'] as Fields | undefined)?.['value'])
  }
  /** Puts content into the browser's clipboard, from an empty page that no site sees. */
  async #copy(content: Fields): Promise<void> {
    const { targetId } = await this.#protocol.send('Target.createTarget', { url: BLANK, newWindow: true, background: true }), page = String(targetId)
    try {
      const { result } = await this.#protocol.within(page, async send => {
        // A page copies only while it has the focus, and this one stays behind.
        await send('Emulation.setFocusEmulationEnabled', { enabled: true })
        return send('Runtime.evaluate', { userGesture: true, returnByValue: true, expression: `(content => {
          document.body.innerHTML = '<textarea>x</textarea>'
          document.body.firstChild.select()
          document.addEventListener('copy', event => {
            event.preventDefault()
            event.clipboardData.setData('text/plain', content.text)
            if (content.html !== undefined) event.clipboardData.setData('text/html', content.html)
          }, { once: true })
          return document.execCommand('copy')
        })(${JSON.stringify(content)})` })
      }) as { result?: Fields }
      if (result?.['value'] !== true) throw new SdkError('the browser did not take the content into its clipboard')
    } finally { await this.#protocol.send('Target.closeTarget', { targetId: page }).catch(() => undefined) }
  }
  /** The command can be answered before the tab disappears. Only the
   *  destruction event removes a tab from its space, including on failure. */
  async #closeTab(tab: Tab): Promise<void> {
    const { targetId } = tab
    if (this.#tabs.get(targetId) !== tab) return
    const gone = Promise.withResolvers<void>()
    this.#destroyed.set(tab, gone.resolve)
    tab.closing = true
    try {
      const asked = this.#protocol.send('Target.closeTarget', { targetId }, undefined, END_MS).then(result => {
        if (result['success'] === false) throw new SdkError('the browser refused to close a tab')
        return gone.promise
      })
      await within(END_MS, Promise.race([gone.promise, asked]), () => { throw new SdkError('the browser did not confirm that a tab closed') })
    } finally {
      this.#destroyed.delete(tab)
      tab.closing = false
    }
  }

  /** Changing who controls a space is exclusive. A failed save or focus
   * change must not silently give a person's space back to the agent. */
  async #transfer(space: Space, owner: Ownership, name?: string): Promise<void> {
    if (this.#held) throw new SdkError('the browser is ending. Check the space when it starts again')
    if (this.#changing.has(space)) throw new SdkError('a tab is opening. Check the space before transferring it')
    this.#passing.add(space)
    try {
      if (owner === 'agentDelegatedToUser' && space.active) {
        await this.#protocol.send('Target.activateTarget', { targetId: space.active.targetId }, undefined, FOCUS_MS)
      }
      if (name) space.name = name
      space.ownership = owner
      const saved = this.#save()
      const prefix = `task space ${space.id} now belongs to ${owner}`
      if (!saved) throw new SdkError(`${prefix} but the browser is ending and could not save it`)
      const tabs = [...space.tabs]
      const focus = tabs.map(tab => tab.focus.pending)
      const [written, ...changes] = await Promise.allSettled([saved, ...focus] as const)
      const failed = changes.find(change => change.status === 'rejected')
      const issues: string[] = []
      if (written.status === 'rejected') issues.push(`saving failed: ${reason(written.reason)}`)
      if (failed) issues.push(`focus change unconfirmed: ${reason(failed.reason)}`)
      // A popup can join while its opener is awaiting confirmation. Its
      // focus and the later write are outside the results collected here.
      if (space.tabs.size !== tabs.length || tabs.some(tab => !space.tabs.has(tab))) {
        issues.push('the tabs changed during the transfer')
      }
      if (issues.length) throw new SdkError(`${prefix} but ${issues.join(', ')}. Check the space before continuing`)
    } finally { this.#passing.delete(space) }
  }

  /** A new tab that has started must finish before a close or transfer. */
  async #change<T>(space: Space, work: () => Promise<T>): Promise<T> {
    this.#changing.set(space, (this.#changing.get(space) ?? 0) + 1)
    try { return await work() }
    finally {
      const left = (this.#changing.get(space) ?? 1) - 1
      if (left === 0) this.#changing.delete(space)
      else this.#changing.set(space, left)
    }
  }

  async #closeSpace(space: Space): Promise<string> {
    if (this.#held) throw new SdkError('the browser is ending. Check the space when it starts again')
    if (this.#changing.has(space)) throw new SdkError('the task space is changing. Check its tabs before closing it')
    this.#closing.add(space)
    try {
      const tabs = [...space.tabs]
      await this.#signs?.release(tabs)
      const answers = await Promise.allSettled(tabs.map(tab => this.#closeTab(tab)))
      if (space.tabs.size > 0) {
        const failure = answers.find(answer => answer.status === 'rejected')
        const why = failure ? reason(failure.reason) : 'another tab opened'
        throw new SdkError(`task space ${space.id} was not closed: ${why}. Check the remaining tabs`)
      }
      this.#spaces.delete(space.id)
    } catch (error) {
      this.#save()
      throw error
    } finally {
      this.#closing.delete(space)
    }
    const saved = this.#save()
    if (!saved) throw new SdkError('the browser is ending and could not save the closed space')
    try { await saved }
    catch (error) { throw new SdkError(`the tabs closed but the saved space could not be updated: ${reason(error)}`) }
    return `${space.id} task space closed.`
  }

  /** The space a script works in, while it is the agent's. */
  #controlled(caller: Caller): Space {
    if (caller.space === undefined) throw new SdkError('no task space is selected', 'EGO_TASK_SPACE_NOT_SELECTED')
    const space = this.#found(caller.space)
    if (space.ownership === 'user') throw new SdkError(`task space ${space.id} is not assigned to the agent`, 'EGO_TASK_SPACE_INACTIVE')
    // The key by which the SDK chooses what it tells the script.
    if (space.ownership === 'agentDelegatedToUser') throw new SdkError('manual_takeover', 'EGO_TASK_SPACE_USER_IN_CONTROL')
    return space
  }
  #found(id: Json | undefined): Space {
    const space = typeof id === 'number' ? this.#spaces.get(id) : undefined
    if (space === undefined) throw new SdkError(`Task space not found: ${String(id)}`, 'EGO_TASK_SPACE_NOT_FOUND')
    if (this.#passing.has(space)) throw new SdkError('control of the task space is changing. Check it when the transfer finishes')
    if (this.#closing.has(space)) throw new SdkError('the task space is closing. Check the remaining tabs when it finishes')
    return space
  }
  #tabOf(space: Space, targetId: Json | undefined): Tab {
    const tab = this.#tabs.get(String(targetId))
    if (tab?.space !== space) throw new SdkError('the task space has no such page', 'EGO_WEB_CONTENTS_UNAVAILABLE')
    return tab
  }
  #descriptor = ({ id, name, ownership }: Space): Json => ({ taskId: name, id, name, ownership })

  async #work(caller: Caller, method: string, [first, second]: Json[]): Promise<Json | undefined> {
    switch (method) {
      case 'quit': return this.end()
      case 'stepAside': return this.#stepAside()
      case 'numbering': return this.#numbering
      case 'working':
        caller.resting = first !== true
        if (caller.resting) this.#signs?.leaves(caller, this.#tabs.values())
        return undefined
      case 'listProfiles': return { profiles: [{ ...PROFILE }] }
      case 'listTaskSpaces': await this.#titles(); return { taskSpaces: [...this.#spaces.values()].map(space => space.listed()) }
      case 'useTaskSpace': caller.space = this.#found(first).id; return undefined
      case 'createTaskSpace': {
        if (typeof first !== 'string' || first === '') throw new SdkError('a task space needs a name', 'EGO_INVALID_ARGUMENT')
        if (second !== undefined && second !== null && second !== '' && second !== 'default' && second !== PROFILE.id) throw new SdkError('Profile not found', 'EGO_PROFILE_NOT_FOUND')
        const space = new Space(this.#nextSpace++, first)
        const tab = await this.#open(space, BLANK)
        tab.spare = true
        this.#spaces.set(space.id, space)
        await this.#transfer(space, 'agent')
        return this.#descriptor(space)
      }
      case 'claimTaskSpace': {
        const space = this.#found(first)
        await this.#transfer(space, 'agent', typeof second === 'string' ? second : undefined)
        return this.#descriptor(space)
      }
      case 'takeOverTaskSpace': {
        const space = this.#found(caller.space)
        if (space.ownership === 'user') return this.#descriptor(this.#controlled(caller))
        await this.#transfer(space, 'agent')
        return `${space.id} has been taken over by the agent.`
      }
    }
    const space = this.#controlled(caller)
    switch (method) {
      case 'listTabs': await this.#titles(); return { tabs: space.listTabs() }
      case 'createTab': return this.#change(space, async () => {
        const spares = [...space.tabs].filter(tab => tab.spare && !tab.closing)
        const { targetId } = await this.#open(space, typeof first === 'string' ? first : BLANK)
        // A leftover blank tab is still a tab. If cleanup fails, keep it
        // listed and return the new page that was successfully opened.
        try {
          await this.#signs?.release(spares.filter(tab => tab.spare))
          const answers = await Promise.allSettled(spares.filter(tab => tab.spare && !tab.closing).map(tab => this.#closeTab(tab)))
          const failure = answers.find(answer => answer.status === 'rejected')
          if (failure) throw failure.reason
        } catch (error) { console.error(`a spare tab could not be closed: ${reason(error)}`); this.#save() }
        return { targetId }
      })
      case 'keepToHosts':
        if (!Array.isArray(second) || second.length === 0) throw new SdkError('a page is kept to at least one host', 'EGO_INVALID_ARGUMENT')
        return void await this.#keep(this.#tabOf(space, first), new Set(second.map(String)))
      case 'leftFor': return this.#tabOf(space, first).kept?.left ?? null
      case 'snapshot': {
        const options = (first ?? {}) as Options, tab = space.active
        // The SDK asks for one character to learn who has control.
        if (options.maxResultLength === 1) return { content: '', refs: [] }
        if (tab === undefined) throw new SdkError('the task space has no page', 'EGO_WEB_CONTENTS_UNAVAILABLE')
        return await within(SNAPSHOT_MS, snapshot(tab.targetId, (targetId, work, limit) => this.#protocol.within(targetId, work, limit), options),
          () => { throw new SdkError(`the page did not answer within ${SNAPSHOT_MS}ms`, 'EGO_SNAPSHOT_FAILED') }) as unknown as Json
      }
      case 'copy':
        // On macOS the window's clipboard is the person's, and the SDK minds what is in it.
        if (!this.#headless && platform() === 'darwin') return false
        await this.#copy(typeof first === 'string' ? { text: first } : (first ?? {}) as Fields)
        return true
      case 'handOffTaskSpace':
        if (this.#headless) throw new SdkError('this browser runs without a window, so there is nothing to hand to a person')
        await this.#transfer(space, 'agentDelegatedToUser')
        return `${space.id} has been handed off to the user.`
      case 'completeTaskSpace':
        await this.#transfer(space, 'user')
        return `${space.id} task space completed.`
      case 'closeTaskSpace': return this.#closeSpace(space)
      default: throw new SdkError(`unknown method ${method}`, 'EGO_INVALID_ARGUMENT')
    }
  }

  /** A message of a script to the browser. */
  async #carry(caller: Caller, message: Message): Promise<void> {
    const { method, params = {}, sessionId } = message, { channel } = caller
    try {
      if (channel === undefined) throw new SdkError('the browser gave this script no session', 'EGO_BROWSER_UNAVAILABLE')
      // Chromium takes extensions from this process, for the names of the windows. A script puts none into the person's profile.
      if (method?.startsWith('Extensions.')) { channel.answer(message, { error: { code: REFUSED, message: `${method} is not for scripts` } }); return }
      const space = this.#controlled(caller), tab = sessionId === undefined ? this.#tabs.get(String(params['targetId'])) : undefined
      const inside = sessionId === undefined ? undefined : channel.pageOf(sessionId), page = this.#tabs.get(inside ?? '')
      // What a script sent last can come here after it has ended, and the SDK sends some things between two commands.
      if (page && !caller.resting && this.#callers.has(caller)) this.#signs?.works(page, caller)
      if (page?.dialog && await this.#beside(channel, message, page, page.dialog)) return
      if (tab && method === 'Target.attachToTarget') { tab.used = true; tab.spare = false }
      if (tab && method === 'Target.closeTarget') { tab.closing = true; await this.#signs?.release([...(tab.space?.tabs ?? [tab])].filter(({ closing }) => closing)) }
      if (tab && method === 'Target.activateTarget') {
        if (tab.space === space) space.active = tab
        // The SDK does this before each step. Chromium would bring the tab before
        // the one that a person looks at, and a page of a Keeper needs no such thing.
        channel.answer(message, { result: {} })
        return
      }
      if (page && this.#signs && method === 'Page.captureScreenshot') {
        const taken = await this.#signs.bare(page, caller)
        this.#protocol.ask({ method, params, ...(sessionId === undefined ? {} : { sessionId }) }, ({ result, error }) => { taken(); channel.answer(message, error ? { error } : { result: result ?? {} }) })
        return
      }
      if (method === 'Input.dispatchMouseEvent' && inside !== undefined && !page?.dialog) await this.#point(caller, channel, message, inside, page)
      else channel.send(message)
    } catch (error) { caller.tell({ refused: toWire(error) }) }
  }
  /** Brings the mouse to where a script puts it, past what lies between. */
  async #point(caller: Caller, channel: Channel, message: Message, targetId: string, tab: Tab | undefined): Promise<void> {
    const { params = {}, sessionId } = message, { type, x, y, buttons } = params
    if (typeof x !== 'number' || typeof y !== 'number') { channel.send(message); return }
    const reached = (point: Point | undefined) => {
      if (point) this.#mouse.set(targetId, point); else this.#mouse.delete(targetId)
      if (tab) this.#signs?.pointed(tab)
    }
    // A drag goes the way that the script gave it: what it passes can take what it carries.
    if (type === 'mouseMoved' && !buttons) {
      const dialog = new AbortController(), stop = () => { dialog.abort() }
      if (tab) this.#dialogs.once(tab.targetId, stop)
      const refusal = await approach(params, { x, y }, { ask: (method, asked) => this.#protocol.send(method, asked, sessionId), from: this.#mouse.get(targetId), reached, dialog: dialog.signal })
      if (tab) this.#dialogs.off(tab.targetId, stop)
      // The script hears of the dialog in its own session, which has to come before the refusal. This answer comes after it.
      if (dialog.signal.aborted) await this.#protocol.send('Browser.getVersion').catch(() => undefined)
      if (refusal !== undefined) { channel.answer(message, { error: { code: REFUSED, message: refusal } }); return }
      // A person can have taken the space meanwhile.
      this.#controlled(caller)
    }
    channel.send(message, () => { reached({ x, y }) })
  }
  /** Does what a dialog keeps a page from doing, and says whether it did. The page answers nothing until the dialog is gone. */
  async #beside(channel: Channel, message: Message, tab: Tab, dialog: Fields): Promise<boolean> {
    const { method, params = {}, sessionId } = message
    switch (method) {
      case 'Page.handleJavaScriptDialog': {
        // Chromium takes the answer in a session that was there as the dialog opened.
        const watched = await tab.watched
        if (watched === undefined) return false
        this.#protocol.ask({ method, params, sessionId: watched }, ({ result, error }) => { channel.answer(message, error ? { error } : { result: result ?? {} }) })
        return true
      }
      case 'Page.enable': case 'Network.enable': case 'Target.setAutoAttach': case 'Page.setInterceptFileChooserDialog':
        // The SDK switches these on before each step, and waits for every one that is not answered. What it sends
        // next comes after them in the page too, so it can go on: to the dialog, which the script is told of here.
        this.#protocol.ask({ method, params, ...(sessionId === undefined ? {} : { sessionId }) }, () => undefined)
        if (method === 'Page.enable') channel.happened(tab.targetId, { method: 'Page.javascriptDialogOpening', params: dialog })
        channel.answer(message, { result: {} })
        return true
      default: return false
    }
  }

  async serve(socket: Socket): Promise<void> {
    const caller: Caller = { space: undefined, resting: false, channel: undefined, tell: told => { if (socket.writable) socket.write(JSON.stringify(told) + '\n') } }
    this.#callers.add(caller)
    socket.on('error', () => undefined)
    socket.once('close', () => {
      this.#callers.delete(caller)
      this.#signs?.leaves(caller, this.#tabs.values())
      if (caller.channel) void this.#protocol.close(caller.channel).catch(() => undefined)
    })
    const opened = this.#protocol.channel(cdp => { caller.tell({ cdp }) }).then(channel => {
      caller.channel = channel
      if (socket.destroyed) void this.#protocol.close(channel).catch(() => undefined)
    }, () => undefined)
    // Messages reach the browser in the order they were sent, so a wait that was asked for before a click is there before the click.
    let turn: Promise<unknown> = opened
    lines(socket, line => {
      const asked = JSON.parse(line) as Asked
      if ('cdp' in asked) { turn = turn.then(() => this.#carry(caller, asked.cdp)); return }
      const { id, method, args } = asked
      const answered = turn.then(() => this.#work(caller, method, args)).then(
        value => { caller.tell({ id, ok: true, ...(value === undefined ? {} : { value }) }) },
        (error: unknown) => { caller.tell({ id, ok: false, error: toWire(error) }) })
      // What follows a change of the space has to find it changed. A snapshot changes nothing.
      if (method !== 'snapshot' && method !== 'quit') turn = answered
    })
  }

  /**
   * Whether this browser ends, so that the caller starts the one that was
   * installed over it. It stays while another script is connected and while a
   * person has a page: both have more in it than what is opened again.
   */
  async #stepAside(): Promise<boolean> {
    const replaced = await this.#program.replaced()
    if (this.#ending) return true
    const persons = [...this.#tabs.values()].some(({ space }) => space?.ownership !== 'agent')
    if (!replaced || this.#callers.size > 1 || persons) return false
    void this.end()
    return true
  }

  get ending(): boolean { return this.#ending !== undefined }
  /** Ends the browser, by force when it does not end by itself. */
  end(): Promise<undefined> { return this.#ending ??= this.#ends() }
  async #ends(): Promise<undefined> {
    await this.settled()
    // The browser takes a moment to end. A script that comes meanwhile waits
    // for this process as for one that starts, and then starts the next.
    await writeFile(this.#place.starting, String(process.pid)).catch(() => undefined)
    await rm(this.#place.socket, { force: true })
    await this.#signs?.end()
    void this.#protocol.send('Browser.close').catch(() => undefined)
    await Promise.race([this.#running.ended, delay(END_MS, undefined, { ref: false })])
    this.#running.process.kill('SIGKILL')
    return undefined
  }
}

/** Runs the browser until it ends: closed by a person, by `quit`, or by itself. */
export async function serve(place: Home, settings: { browser?: string; headless: boolean }, ready: () => void): Promise<void> {
  await mkdir(place.folder, { recursive: true, mode: 0o700 })
  await chmod(place.folder, 0o700)
  await mkdir(place.ledger, { recursive: true })
  const file = await program()
  const headless = settings.headless || !hasScreen()
  // Whoever ends this process ends the browser with it, also while it starts.
  const starting = new AbortController()
  let host: Host | undefined
  for (const signal of ['SIGINT', 'SIGTERM'] as const) process.on(signal, () => { if (host) void host.end(); else starting.abort() })
  const running = await startChromium({ program: await findChromium(settings.browser), profile: place.profile, headless, signal: starting.signal })
  let server: Server | undefined
  try {
    const started = host = await Promise.race([Host.start(running, place, headless, file), running.ended.then(() => { throw new SdkError('the browser ended at its start') })])
    // The browser holds the lock of its profile, so whatever lies at this path is left from one that ended.
    await rm(place.socket, { force: true })
    const listening = server = createServer(socket => { void started.serve(socket) })
    await new Promise<void>((resolve, reject) => { listening.once('error', reject).listen(place.socket, resolve) })
    await rm(place.starting, { force: true })
    ready()
    await running.ended
    await started.settled()
  } finally {
    server?.close()
    await rm(place.socket, { force: true })
    if (running.process.exitCode === null) running.process.kill()
    // A browser that ended by itself left this to whoever starts the next one.
    if (host?.ending) await rm(place.starting, { force: true })
  }
}
