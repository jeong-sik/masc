// A headless Chromium that this program starts, and talks to over a pipe. No
// port is opened, so nothing else on the machine can reach it.
import { type ChildProcess, spawn } from 'node:child_process'
import { mkdir, mkdtemp, readdir, rm, writeFile } from 'node:fs/promises'
import { platform, tmpdir } from 'node:os'
import { join } from 'node:path'
import type { Readable, Writable } from 'node:stream'
import { setTimeout as pause } from 'node:timers/promises'
import { reason } from '../reason.ts'

type Json = Record<string, unknown>
interface Message { id?: number; method?: string; params?: Json; result?: Json; error?: { message: string }; sessionId?: string }
interface Waiting { method: string; sessionId: string | undefined; resolve: (result: Json) => void; reject: (why: Error) => void }

/** The browser ended, or the process that held one of its pages. */
export class BrowserGone extends Error {}

/** A function that runs in the page. It is sent as text, and so are the functions in `uses`, which it calls there by their names, and all that those use. */
export type Work<A extends readonly unknown[], R> = ((...input: A) => R | Promise<R>) & { readonly uses?: readonly Used[] }
interface Used { (...input: never): unknown; readonly uses?: readonly Used[] }
const withTheirs = (uses: readonly Used[] = []): Used[] => [...new Set(uses.flatMap(one => [one, ...withTheirs(one.uses)]))]

export interface Page {
  call(method: string, params?: Json): Promise<Json>
  /** Runs a self-contained function in the page and brings its result back. */
  run<A extends readonly unknown[], R>(work: Work<A, R>, ...input: A): Promise<R>
  once(method: string): Promise<Json>
  on(method: string, heard: (params: Json) => void): void
  close(): Promise<void>
}

export interface Browser {
  readonly product: string
  /** A page that runs none of its own scripts. */
  open(): Promise<Page>
  /** The numbers of its processes. */
  programs(): Promise<number[]>
  /** Ends it, and takes its folder away. */
  close(): Promise<void>
  /** Comes when it has ended, for whatever reason. */
  readonly gone: Promise<void>
}

const FLAGS = [
  // A headless shell is so without being told. An installed Chrome would open a window.
  '--headless', '--remote-debugging-pipe', '--no-first-run', '--hide-scrollbars', '--mute-audio', '--disable-extensions',
  '--disable-background-networking', '--disable-sync', '--disable-component-update', '--force-color-profile=srgb',
  // A drawing carries all it needs. No name resolves, and every connection,
  // to this machine too, goes to a proxy that is not there.
  '--host-resolver-rules=MAP * ~NOTFOUND', '--proxy-server=http://127.0.0.1:9', '--proxy-bypass-list=<-loopback>',
  // Calls from page to page go over UDP and ask no proxy, unless they are told to. An installed Chrome knows the first name of this, a headless shell the second.
  '--webrtc-ip-handling-policy=disable_non_proxied_udp', '--force-webrtc-ip-handling-policy=disable_non_proxied_udp',
  // A frame with a sandbox lives in the process of its page, so that what is switched off for the page is off in there.
  // In a process of its own such a frame ran its scripts, and one that was written out in its page ended the browser.
  // The second one takes what lies out of sight for painted, also when it has changed. A picture makes the window as
  // large as the page, and what came into sight by that was a field of its colour now and then, without its letters.
  '--disable-features=IsolateSandboxedIframes,CCSlimming',
  // Desktop baseline: without being told, a headless browser on a machine with no mouse misses `(hover: hover)` and `(pointer: fine)`.
  // Phone frames switch to `(pointer: coarse)` / `(hover: none)` per session via CDP `Emulation.setTouchEmulationEnabled` and
  // `Emulation.setEmitTouchEventsForMouse`, and non-phone frames disable both to restore the desktop baseline.
  // The last of them has a page paint all of itself, also what lies beyond its window. The picture of a phone needs that, see `shoot` in look.ts.
  '--blink-settings=primaryHoverType=2,availableHoverTypes=2,primaryPointerType=4,availablePointerTypes=4,mainFrameClipsContent=false',
  // Lets `drawAll` in rest.ts stop pictures that move, such as a GIF. The setting that does so for all of a page, `imageAnimationPolicy`, stops the clocks of its drawings too, before they have begun.
  '--enable-blink-features=CSSImageAnimation',
  // One picture of one drawing is the same on every run. A graphics card that paints it gives thousands of points another colour the next time, by one step,
  // and one that a machine only imitates let whoever waited for the picture of a poster wait for minutes.
  '--font-render-hinting=none', '--disable-lcd-text', '--disable-partial-raster', '--disable-gpu-rasterization',
  // A box that scrolls is drawn as a layer of its own, and a picture that does
  // not wait for all of them shows such a box without its words.
  '--run-all-compositor-stages-before-draw',
]

/**
 * Only a headless shell hears `--font-render-hinting`. An installed Chrome on Linux asks Fontconfig, which has it hint
 * unless it is told otherwise: the strokes of letters then move to whole rows of points. Where those rows lie is
 * reckoned from a few letters that a cut font may not have, so a page came out otherwise than with its whole fonts.
 */
const UNHINTED = '<fontconfig><match target="font"><edit name="hinting" mode="assign"><bool>false</bool></edit></match></fontconfig>'
async function leaveLetters(home: string): Promise<void> {
  const folder = join(home, '.config', 'fontconfig')
  await mkdir(folder, { recursive: true })
  await writeFile(join(folder, 'fonts.conf'), UNHINTED)
}

/**
 * What the functions that read a page know as `document`. An image that is named
 * "body" or "createRange" takes the place of those of its document for whoever
 * asks the document itself.
 */
const DOCUMENT = `new Proxy(globalThis.document, { get(page, name) { const is = Reflect.get(Document.prototype, name, page); return typeof is === 'function' ? is.bind(page) : is } })`

/** The folder of a browser names the program that started it. */
const PROFILE = /^design-eyes-(\d+)-/
const TRIES = { maxRetries: 5, retryDelay: 200 }

/**
 * Takes away the folders of programs that were killed. A browser ends by
 * itself when the program that holds its pipe is gone, but its folder stays.
 */
export async function clearProfiles(): Promise<void> {
  const here = tmpdir()
  for (const name of await readdir(here)) {
    const owner = Number(PROFILE.exec(name)?.[1])
    // One that cannot be taken away, such as that of another user, stays.
    if (owner && !runs(owner)) await rm(join(here, name), { recursive: true, force: true, ...TRIES }).catch(() => undefined)
  }
}
const runs = (program: number): boolean => {
  try { process.kill(program, 0); return true }
  // One that belongs to another user runs too.
  catch (problem) { return problem instanceof Error && 'code' in problem && problem.code === 'EPERM' }
}

/** In ms. A picture of an empty page comes within a fraction of a second. Where a busy machine takes longer, one more empty page does no harm. */
const A_PICTURE = 5_000

/** Starts a browser. `ending` stops it, also while it is still starting. */
export async function startBrowser(program: string, ending?: AbortSignal): Promise<Browser> {
  const profile = await mkdtemp(join(tmpdir(), `design-eyes-${process.pid}-`))
  if (platform() === 'linux') await leaveLetters(profile)
  const child: ChildProcess = spawn(program, [...FLAGS, `--user-data-dir=${profile}`, 'about:blank'],
    // It draws what others wrote, so it gets nothing of what this program was given: no variable, and no home but its own folder.
    { env: { HOME: profile, TMPDIR: profile }, stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'], killSignal: 'SIGKILL', ...(ending ? { signal: ending } : {}) })
  // Where this program may open no more files there is no child and no pipe to it, and the error comes a moment later.
  const pipes = child.stdio as ChildProcess['stdio'] | undefined, write = pipes?.[3] as Writable | undefined, read = pipes?.[4] as Readable | undefined
  const waiting = new Map<number, Waiting>(), listeners = new Map<string, Set<(m: Message) => void>>()
  let next = 0, alive = true
  let left: () => void
  const gone = new Promise<void>(resolve => { left = resolve })
  let cleared: Promise<void> | undefined
  /** Tells those who wait for the browser, or for one of its pages, that no answer comes. */
  const lose = (why: string, sessionId?: string) => {
    for (const [id, asked] of waiting) if (sessionId === undefined || asked.sessionId === sessionId) { waiting.delete(id); asked.reject(new BrowserGone(`${asked.method}: ${why}`)) }
  }
  const end = (why: string) => {
    if (!alive) return
    alive = false
    lose(why)
    cleared = rm(profile, { recursive: true, force: true, ...TRIES }).catch(() => undefined)
    left()
  }
  // A program that never ran has no exit. One that was told to end has both.
  child.once('error', problem => { if (child.pid === undefined) end(reason(problem)) })
  child.once('exit', (code, signal) => end(`the browser ended (${signal ?? code})`))
  write?.on('error', () => undefined)

  const parts: Buffer[] = []
  read?.on('data', (chunk: Buffer) => {
    let from = 0
    for (let at = chunk.indexOf(0); at >= 0; at = chunk.indexOf(0, from)) {
      parts.push(chunk.subarray(from, at))
      const message = JSON.parse(Buffer.concat(parts).toString('utf8')) as Message
      parts.length = 0
      from = at + 1
      if (message.id !== undefined) {
        const asked = waiting.get(message.id)
        waiting.delete(message.id)
        if (message.error) asked?.reject(new Error(`${asked.method}: ${message.error.message}`))
        else asked?.resolve(message.result ?? {})
      } else for (const heard of listeners.get(`${message.sessionId ?? ''} ${message.method}`) ?? []) heard(message)
    }
    if (from < chunk.length) parts.push(chunk.subarray(from))
  })

  const send = (method: string, params: Json, sessionId?: string) => new Promise<Json>((resolve, reject) => {
    if (!alive) { reject(new BrowserGone(`${method}: the browser is not running`)); return }
    const id = ++next
    waiting.set(id, { method, sessionId, resolve, reject })
    write?.write(`${JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) })}\0`)
  })

  const listen = (sessionId: string, method: string, heard: (m: Message) => void) => {
    const key = `${sessionId} ${method}`, set = listeners.get(key) ?? new Set()
    set.add(heard); listeners.set(key, set)
    return () => { set.delete(heard); if (!set.size) listeners.delete(key) }
  }

  const close = async () => {
    // The profile is disposable. A busy browser can take minutes to exit on its own.
    if (alive) child.kill('SIGKILL')
    await gone
    await cleared
  }
  const { product } = await send('Browser.getVersion', {}).catch(async (problem: unknown) => {
    // A browser can refuse a command and keep running. Nobody else has its handle yet.
    await close()
    throw problem
  })
  const openPage = async (): Promise<Page> => {
    // Its own context: one drawing shares no cache, storage or cookie with another.
    const { browserContextId } = await send('Target.createBrowserContext', { disposeOnDetach: true })
    const { targetId } = await send('Target.createTarget', { url: 'about:blank', browserContextId })
    const { sessionId: session } = await send('Target.attachToTarget', { targetId, flatten: true })
    const id = String(session)
    await send('Emulation.setScriptExecutionDisabled', { value: true }, id)
    let here = true
    // The process of a page can die alone, such as for want of memory. The
    // browser goes on then, and never answers what was asked of that page.
    listen(id, 'Inspector.targetCrashed', () => { here = false; lose('the page ended', id) })
    const call = (method: string, params: Json = {}) => (here ? send(method, params, id) : Promise.reject(new BrowserGone(`${method}: the page has ended`)))
    return {
      call,
      async run(work, ...input) {
        // What it finds comes back as text: the browser refuses to send an object that holds very many others.
        const { result, exceptionDetails } = await call('Runtime.evaluate',
          { expression: `(async () => { const document = ${DOCUMENT}\n${withTheirs(work.uses).map(String).join('\n')}\nreturn JSON.stringify(await (${String(work)})(...${JSON.stringify(input)})) })()`, returnByValue: true, awaitPromise: true }) as
          { result?: { value?: string }; exceptionDetails?: { text: string; exception?: { description?: string } } }
        if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text)
        return (result?.value === undefined ? undefined : JSON.parse(result.value)) as never
      },
      once(method) {
        const heard = new Promise<Json>((resolve, reject) => {
          const mark = ++next, stop = listen(id, method, m => { stop(); waiting.delete(mark); resolve(m.params ?? {}) })
          waiting.set(mark, { method, sessionId: id, resolve, reject })
        })
        // Whoever asked can have given up by the time that the browser ends.
        heard.catch(() => undefined)
        return heard
      },
      on: (method, heard) => { listen(id, method, m => heard(m.params ?? {})) },
      async close() {
        for (const key of [...listeners.keys()]) if (key.startsWith(`${id} `)) listeners.delete(key)
        // One of a browser that has ended is closed already.
        await send('Target.disposeBrowserContext', { browserContextId }).catch((problem: unknown) => { if (!(problem instanceof BrowserGone)) throw problem })
      },
    }
  }

  /**
   * Now and then a browser never draws the first page that it opens. That page is loaded, is laid out and answers, but
   * no picture of it ever comes. A new page is drawn then, and no later page was ever seen to do that. So the first one
   * is an empty page that nobody needs.
   */
  const wake = async () => {
    const first = await openPage(), pages = [first]
    try {
      const drawn = first.call('Page.captureScreenshot').then(() => true)
      if (await Promise.race([drawn, pause(A_PICTURE, false, { ref: false })])) return
      console.error(`the browser did not draw its first page within ${A_PICTURE / 1000} s, so it gets another one`)
      const second = await openPage()
      pages.push(second)
      await Promise.race([drawn, second.call('Page.captureScreenshot')])
    } finally { await Promise.all(pages.map(page => page.close())) }
  }
  let awake: Promise<void> | undefined
  return {
    product: String(product),
    gone,
    async open() {
      // The empty page can die alone. Whoever asks next has the browser try again.
      await (awake ??= wake().catch((problem: unknown) => { awake = undefined; throw problem }))
      return openPage()
    },
    async programs() {
      const { processInfo } = await send('SystemInfo.getProcessInfo', {}) as { processInfo: { id: number }[] }
      return processInfo.map(p => p.id)
    },
    close,
  }
}
