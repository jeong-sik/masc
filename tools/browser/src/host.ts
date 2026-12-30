// The process that holds the browser. Scripts come and go, and each has its
// own connection; the browser, its spaces and its sign-ins stay.
import { createHash } from 'node:crypto'
import { chmod, mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { type Server, type Socket, createServer } from 'node:net'
import { homedir } from 'node:os'
import { basename, extname, join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { type Download, type FileChooser, errors } from 'playwright-core'
import { type Running, startChromium } from './chromium.ts'
import { type Fields, type Json, SdkError, reason, toWire } from './errors.ts'
import { pageWork, screenshot } from './page-work.ts'
import { type Home, findChromium, hasScreen } from './place.ts'
import { registerSelectors } from './selectors.ts'
import { PROFILE, Space, type Stored, stored } from './space.ts'
import { type Tab, Tabs } from './tab.ts'
import { type Answer, type Place, type Request, lines } from './wire.ts'

const fields = (value: Json | undefined): Fields => value !== null && typeof value === 'object' && !Array.isArray(value) ? value : {}
const EVENT_MS = 30_000
// How long the browser has to outlive a closed tab for the tab to count as closed.
const OUTLIVED_MS = 2_000
// How long a page that is opened again may hold up the first script.
const RETURN_MS = 5_000
// How long the browser may take to write its profile down and end.
const END_MS = 10_000
const limitOf = (given: Json | undefined) => { const { timeout } = fields(given); return typeof timeout === 'number' ? timeout : EVENT_MS }

/** What a script gets to know of a page. */
const face = (space: Space, tab: Tab): Fields => ({ spaceId: space.id, ...(tab.label === undefined ? {} : { label: tab.label }), targetId: tab.targetId, openedBy: tab.openedBy })
const READ_WITHOUT_CONTROL = new Set(['url', 'title', 'info'])

type Handle = { download: Download } | { chooser: FileChooser; tab: Tab }
/** One script's process, and the files it was handed. */
class Caller {
  readonly handles = new Map<number, Handle>()
  #next = 1
  keep(handle: Handle): number { this.handles.set(this.#next, handle); return this.#next++ }
}

/** An event of a page, or the contract's error for one that did not come. */
async function event<T>(name: string, given: Json | undefined, wait: (timeout: number) => Promise<T>): Promise<T> {
  const timeout = limitOf(given)
  return wait(timeout).catch((error: unknown) => {
    if (error instanceof errors.TimeoutError) throw new SdkError(`no ${name} came within ${timeout}ms`, { code: 'EGO_EVENT_TIMEOUT', timeoutMs: timeout }, 'TimeoutError')
    throw new SdkError(`no ${name} came: ${reason(error)}`)
  })
}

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
  readonly #callers = new Set<Caller>()
  /** The tabs that a person opened in a window of their own. */
  readonly #outside = new Set<Tab>()
  readonly #program: Program
  readonly #running: Running
  readonly #place: Home
  readonly #headless: boolean
  #nextSpace = 1
  #tabs!: Tabs
  #saving: Promise<void> = Promise.resolve()
  #held = true
  #ending: Promise<undefined> | undefined

  private constructor(running: Running, place: Home, headless: boolean, program: Program) {
    this.#running = running; this.#place = place; this.#headless = headless; this.#program = program
  }

  static async start(running: Running, place: Home, headless: boolean, program: Program): Promise<Host> {
    const host = new Host(running, place, headless, program)
    host.#tabs = await Tabs.of(running.browser, tab => { host.#came(tab) }, tab => { host.#left(tab) })
    await host.#restore()
    host.#held = false
    host.#save()
    return host
  }

  #came(tab: Tab): void {
    if (tab.space) tab.space.join(tab); else this.#outside.add(tab)
    // What a person downloads goes where they look for it. A script's downloads go to the script.
    tab.page.on('download', download => { if (tab.space?.ownership !== 'agent') void toPerson(download).catch((error: unknown) => { console.error(`a download was not saved: ${reason(error)}`) }) })
    tab.page.on('framenavigated', frame => {
      if (frame !== tab.page.mainFrame()) return
      if (/^https?:/.test(frame.url())) tab.returning = undefined
      this.#save()
    })
    this.#save()
  }

  // A browser that ends closes its tabs one by one first. They are what the
  // next one opens again, so a closed tab is written down once the browser has
  // outlived it.
  #left(tab: Tab): void {
    tab.space?.leave(tab)
    this.#outside.delete(tab)
    setTimeout(() => { this.#save() }, OUTLIVED_MS).unref()
  }

  #save(): void {
    if (this.#held) return
    this.#saving = this.#saving.then(async () => {
      const draft = `${this.#place.spaces}.new`
      await writeFile(draft, JSON.stringify({ nextSpace: this.#nextSpace, spaces: [...this.#spaces.values()].map(stored) }), { mode: 0o600 })
      await rename(draft, this.#place.spaces)
    }).catch((error: unknown) => { console.error(`the spaces were not saved: ${reason(error)}`) })
  }
  /** Nothing is written down after this. */
  async settled(): Promise<void> { this.#held = true; await this.#saving }

  /** Opens the spaces again that were there when the browser last ended. */
  async #restore(): Promise<void> {
    const text = await readFile(this.#place.spaces, 'utf8').catch((error: NodeJS.ErrnoException) => { if (error.code === 'ENOENT') return undefined; throw error })
    if (text === undefined) return
    const { nextSpace, spaces } = JSON.parse(text) as { nextSpace: number; spaces: Stored[] }
    this.#nextSpace = nextSpace
    const returned: Promise<unknown>[] = []
    for (const { id, name, ownership, nextLabel, pages } of spaces) {
      const space = new Space(id, name, ownership, nextLabel)
      this.#spaces.set(id, space)
      for (const { label, openedBy, url } of pages) {
        if (!/^https?:/.test(url)) continue
        const tab = await this.#tabs.open(space)
        tab.openedBy = openedBy
        tab.label = label ?? undefined
        tab.returning = url
        returned.push(tab.page.goto(url, { waitUntil: 'commit' }).catch(() => undefined))
      }
      space.nextLabel = nextLabel
    }
    await Promise.race([Promise.all(returned), delay(RETURN_MS)])
  }

  #space(id: number): Space {
    const space = this.#spaces.get(id)
    if (space === undefined) throw new SdkError(`there is no task space ${id}`)
    return space
  }
  /** The space of a name or a number. */
  #named(which: Json | undefined): Space | undefined {
    if (typeof which === 'number') return this.#spaces.get(which)
    const named = [...this.#spaces.values()].filter(space => space.name === which)
    if (named.length > 1) throw new SdkError(`${named.length} task spaces are named ${JSON.stringify(which)}; use an id`)
    return named[0]
  }
  #opened(space: Space): Json {
    return { spaceId: space.id, name: space.name, ownership: space.ownership, ...(space.active ? { userPage: face(space, space.active) } : {}) }
  }
  #tab(space: Space, wanted: { label?: string; targetId?: string }): Tab {
    const tab = [...space.tabs].find(tab => wanted.targetId === undefined ? tab.label === wanted.label : tab.targetId === wanted.targetId)
    if (tab === undefined) throw new SdkError(`Page ${wanted.label ?? wanted.targetId ?? ''} is not in task space ${space.id}`)
    return tab
  }
  #agentHas(space: Space): void {
    if (space.ownership !== 'agent') throw new SdkError(`task space ${space.id} is in the user's control`, { code: 'EGO_TASK_SPACE_USER_IN_CONTROL', ownership: space.ownership })
  }

  async #browserWork(method: string, [which, given]: Json[]): Promise<Json | undefined> {
    switch (method) {
      case 'profiles': return [{ ...PROFILE }]
      case 'listTaskSpaces': return [...this.#spaces.values()].map(space => ({
        id: space.id, name: space.name, createdBy: 'agent', ownership: space.ownership, profileId: PROFILE.id, profileName: PROFILE.name }))
      case 'taskSpace': {
        const { profileId } = fields(given), known = this.#named(which)
        if (known) {
          if (profileId !== undefined) throw new SdkError(`task space ${JSON.stringify(known.name)} exists; a profile is chosen only for a new one`)
          if (known.ownership === 'user') throw new SdkError(`task space ${JSON.stringify(known.name)} belongs to the user; claim it first`)
          return this.#opened(known)
        }
        if (typeof which !== 'string' || which.trim() === '') throw new SdkError(`there is no task space ${String(which)}`)
        if (profileId !== undefined && profileId !== PROFILE.id) throw new SdkError(`there is no profile ${JSON.stringify(profileId)}`)
        const space = new Space(this.#nextSpace++, which)
        this.#spaces.set(space.id, space)
        this.#save()
        return this.#opened(space)
      }
      case 'claimTaskSpace': case 'takeOverTaskSpace': {
        const space = this.#named(which), from = method === 'claimTaskSpace' ? 'user' : 'agentDelegatedToUser'
        if (space === undefined) throw new SdkError(`there is no task space ${String(which)}`)
        if (space.ownership !== from) throw new SdkError(`task space ${space.id} is held as ${space.ownership}, not as ${from}`)
        space.give('agent')
        this.#save()
        return this.#opened(space)
      }
      default: throw new SdkError(`unknown method ${method}`)
    }
  }

  async #spaceWork(space: Space, method: string, [first, second]: Json[]): Promise<Json | undefined> {
    switch (method) {
      case 'tabs': {
        // The browser answers this also while a dialog or a busy script stops the page.
        const { targetInfos } = await this.#tabs.root.send('Target.getTargets')
        return [...space.tabs].flatMap(tab => {
          const info = targetInfos.find(info => info.targetId === tab.targetId)
          return info ? [{ ...face(space, tab), title: info.title, url: tab.page.url(), active: space.active === tab }] : []
        })
      }
      case 'waitForControl': {
        const limit = limitOf(first)
        if (!await space.returned(limit)) throw new SdkError(`the user kept control of task space ${space.id} for ${limit}ms`, { timeoutMs: limit }, 'TimeoutError')
        return undefined
      }
    }
    this.#agentHas(space)
    switch (method) {
      case 'cdp': {
        const params = fields(second), answer = await this.#tabs.root.send(first as never, params as never) as Json
        if (first === 'Target.activateTarget') space.active = [...space.tabs].find(tab => tab.targetId === params['targetId']) ?? space.active
        return answer
      }
      case 'newPage': return face(space, await this.#tabs.open(space))
      case 'adopt': {
        const tab = this.#tab(space, { targetId: String(first) }), { as: wanted } = fields(second)
        if (tab.label !== undefined) throw new SdkError(`the tab is already ${tab.label}`)
        if (wanted !== undefined && (typeof wanted !== 'string' || wanted.trim() === '' || space.managed(wanted))) throw new SdkError(`the label ${JSON.stringify(wanted)} cannot be given`)
        space.manage(tab, wanted)
        this.#save()
        return face(space, tab)
      }
      case 'release': {
        const tab = space.managed(String(first))
        if (tab === undefined || tab.openedBy !== 'unknown') throw new SdkError('only a Page that was adopted can be released')
        tab.label = undefined
        this.#save()
        return face(space, tab)
      }
      case 'handOff': {
        if (this.#headless) throw new SdkError('this browser runs without a window, so there is nothing to hand to a person')
        if (space.active) await this.#tabs.root.send('Target.activateTarget', { targetId: space.active.targetId })
        space.give('agentDelegatedToUser')
        this.#save()
        return undefined
      }
      case 'finish': return this.#finish(space, first)
      default: throw new SdkError(`unknown method ${method}`)
    }
  }

  /** Ends the task. What stays open goes to the person, and a space that holds nothing more goes away. */
  async #finish(space: Space, keep: Json | undefined): Promise<Json> {
    const managed = [...space.tabs].flatMap(tab => tab.label === undefined ? [] : [{ tab, label: tab.label }])
    const kept = keep === 'all' ? managed.map(({ label }) => label) : Array.isArray(keep) ? keep.map(String) : []
    const missing = kept.filter(label => !space.managed(label))
    if (missing.length > 0) throw new SdkError(`no Page is named ${missing.join(', ')}`)
    const ending = managed.filter(({ label }) => !kept.includes(label))
    // An adopted tab is the person's. It loses its label and stays.
    const closing = ending.filter(({ tab }) => tab.openedBy === 'agent')
    for (const { tab } of ending) if (tab.openedBy === 'unknown') tab.label = undefined
    await Promise.all(closing.map(({ tab }) => tab.page.close()))
    for (const { tab } of closing) space.leave(tab)
    const preserved = [...space.tabs].filter(tab => tab.label === undefined).length
    const closed = keep !== 'all' && space.tabs.size === 0
    if (closed) this.#spaces.delete(space.id); else space.give('user')
    this.#save()
    return { spaceId: space.id, closedSpace: closed, keptManagedLabels: kept, closedManagedLabels: closing.map(({ label }) => label), preservedUnmanagedCount: preserved }
  }

  async #pageWork(caller: Caller, space: Space, tab: Tab, method: string, args: Json[]): Promise<Json | undefined> {
    if (!READ_WITHOUT_CONTROL.has(method)) this.#agentHas(space)
    switch (method) {
      case 'close':
        await tab.page.close()
        space.leave(tab)
        this.#save()
        return undefined
      case 'screenshot': return screenshot(tab, args[0], this.#place.scratch)
      case 'waitForFileChooser': {
        if (tab.choosing) throw new SdkError('this Page is already waiting for a file chooser')
        tab.choosing = true
        try {
          const chooser = await event('file chooser', args[0], timeout => tab.page.waitForEvent('filechooser', { timeout }))
          return { handle: caller.keep({ chooser, tab }), multiple: chooser.isMultiple() }
        } finally { tab.choosing = false }
      }
      case 'waitForEvent': switch (args[0]) {
        case 'popup': return face(space, await this.#tabs.of(await event('popup', args[1], timeout => tab.page.waitForEvent('popup', { timeout }))))
        case 'download': {
          const download = await event('download', args[1], timeout => tab.page.waitForEvent('download', { timeout }))
          return { handle: caller.keep({ download }), url: download.url(), suggestedFilename: download.suggestedFilename() }
        }
        default: throw new SdkError(`there is no event ${JSON.stringify(args[0])} to wait for`)
      }
    }
    const work = Object.hasOwn(pageWork, method) ? pageWork[method] : undefined
    if (work === undefined) throw new SdkError(`unknown method page.${method}`)
    space.active = tab
    return work(tab, args, this.#tabs)
  }

  async #handleWork(handle: Handle | undefined, method: string, [first]: Json[]): Promise<Json | undefined> {
    if (handle === undefined) throw new SdkError('the file handle is no longer there')
    if ('chooser' in handle) {
      if (method !== 'setFiles') throw new SdkError(`unknown method ${method}`)
      const done = await handle.tab.untilDialog(() => handle.chooser.setFiles(first as string | string[]))
      return 'dialog' in done ? { dialog: done.dialog } : {}
    }
    const { download } = handle
    switch (method) {
      case 'saveAs': await download.saveAs(String(first)); return undefined
      case 'path': return download.path()
      case 'failure': return download.failure()
      case 'cancel': await download.cancel(); return undefined
      case 'delete': await download.delete(); return undefined
      default: throw new SdkError(`unknown method ${method}`)
    }
  }

  async #answer(caller: Caller, place: Place, method: string, args: Json[]): Promise<Json | undefined> {
    switch (place.on) {
      case 'browser': return method === 'quit' ? this.end() : method === 'stepAside' ? this.#stepAside() : this.#browserWork(method, args)
      case 'space': return this.#spaceWork(this.#space(place.space), method, args)
      case 'page': { const space = this.#space(place.space); return this.#pageWork(caller, space, this.#tab(space, place), method, args) }
      case 'handle': return this.#handleWork(caller.handles.get(place.handle), method, args)
    }
  }

  serve(socket: Socket): void {
    const caller = new Caller()
    this.#callers.add(caller)
    socket.once('close', () => { this.#callers.delete(caller) })
    socket.on('error', () => undefined)
    lines(socket, line => {
      const { id, place, method, args } = JSON.parse(line) as Request
      const say = (answer: Answer) => { if (socket.writable) socket.write(JSON.stringify(answer) + '\n') }
      // Requests start in the order they came, so a wait that was asked for before a click is there before the click.
      void this.#answer(caller, place, method, args).then(
        value => { say({ id, ok: true, ...(value === undefined ? {} : { value }) }) },
        (error: unknown) => { say({ id, ok: false, error: toWire(error) }) })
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
    const persons = this.#outside.size > 0 || [...this.#spaces.values()].some(space => space.ownership !== 'agent' && space.tabs.size > 0)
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
    void this.#tabs.root.send('Browser.close').catch(() => undefined)
    await Promise.race([this.#running.ended, delay(END_MS, undefined, { ref: false })])
    this.#running.process.kill('SIGKILL')
    return undefined
  }
}

async function toPerson(download: Download): Promise<void> {
  const folder = join(homedir(), 'Downloads'), name = basename(download.suggestedFilename()) || 'download', end = extname(name)
  await mkdir(folder, { recursive: true })
  for (let copy = 0; ; copy++) {
    const path = join(folder, copy === 0 ? name : `${name.slice(0, name.length - end.length)} (${copy})${end}`)
    // `wx` claims the name, so a file that is there is never written over.
    try { await writeFile(path, '', { flag: 'wx' }) }
    catch (error) { if ((error as NodeJS.ErrnoException).code === 'EEXIST') continue; throw error }
    await download.saveAs(path).catch(async (error: unknown) => { await rm(path, { force: true }); throw error })
    return
  }
}

/** Runs the browser until it ends: closed by a person, by `quit`, or by itself. */
export async function serve(place: Home, settings: { browser?: string; headless: boolean }, ready: () => void): Promise<void> {
  await mkdir(place.folder, { recursive: true, mode: 0o700 })
  await chmod(place.folder, 0o700)
  await rm(place.scratch, { recursive: true, force: true })
  await mkdir(place.scratch, { recursive: true })
  const file = await program()
  await registerSelectors()
  const headless = settings.headless || !hasScreen()
  // Whoever ends this process ends the browser with it, also while it starts.
  const starting = new AbortController()
  let host: Host | undefined
  for (const signal of ['SIGINT', 'SIGTERM'] as const) process.on(signal, () => { if (host) void host.end(); else starting.abort() })
  const running = await startChromium({ program: await findChromium(settings.browser), profile: place.profile, headless, scratch: place.scratch, signal: starting.signal })
  let server: Server | undefined
  try {
    const started = host = await Promise.race([Host.start(running, place, headless, file), running.ended.then(() => { throw new SdkError('the browser ended at its start') })])
    // The browser holds the lock of its profile, so whatever lies at this path is left from one that ended.
    await rm(place.socket, { force: true })
    const listening = server = createServer(socket => { started.serve(socket) })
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
