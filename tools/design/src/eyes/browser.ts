// A headless Chromium that this program starts, and talks to over a pipe. No
// port is opened, so nothing else on the machine can reach it.
import { type ChildProcess, spawn } from 'node:child_process'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type { Readable, Writable } from 'node:stream'

type Json = Record<string, unknown>
interface Message { id?: number; method?: string; params?: Json; result?: Json; error?: { message: string }; sessionId?: string }
interface Waiting { method: string; resolve: (result: Json) => void; reject: (why: Error) => void }

export class BrowserGone extends Error {}

/** A function that runs in the page. It is sent as text, and so are the functions in `uses`, which it calls there by their names. */
export type Work<A extends readonly unknown[], R> = ((...input: A) => R | Promise<R>) & { readonly uses?: readonly ((...input: never) => unknown)[] }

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
  open(): Promise<Page>
  close(): Promise<void>
  readonly gone: Promise<void>
}

const FLAGS = [
  '--remote-debugging-pipe', '--no-first-run', '--hide-scrollbars', '--mute-audio', '--disable-extensions',
  '--disable-background-networking', '--disable-sync', '--disable-component-update', '--force-color-profile=srgb',
  // A drawing carries all it needs. No name resolves, and every connection,
  // to this machine too, goes to a proxy that is not there.
  '--host-resolver-rules=MAP * ~NOTFOUND', '--proxy-server=http://127.0.0.1:9', '--proxy-bypass-list=<-loopback>',
  // One picture of one drawing is the same on every run.
  '--font-render-hinting=none', '--disable-lcd-text', '--disable-partial-raster',
]

export async function startBrowser(program: string): Promise<Browser> {
  const profile = await mkdtemp(join(tmpdir(), 'design-eyes-'))
  const child: ChildProcess = spawn(program, [...FLAGS, `--user-data-dir=${profile}`, 'about:blank'],
    { stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] })
  const write = child.stdio[3] as Writable, read = child.stdio[4] as Readable
  const waiting = new Map<number, Waiting>(), listeners = new Map<string, Set<(m: Message) => void>>()
  let next = 0, alive = true
  let left: () => void
  const gone = new Promise<void>(resolve => { left = resolve })
  const end = (why: string) => {
    if (!alive) return
    alive = false
    for (const { reject, method } of waiting.values()) reject(new BrowserGone(`${method}: ${why}`))
    waiting.clear()
    void rm(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }).catch(() => undefined).then(left)
  }
  child.once('error', problem => end(problem.message))
  child.once('exit', (code, signal) => end(`the browser ended (${signal ?? code})`))
  write.on('error', () => undefined)

  const parts: Buffer[] = []
  read.on('data', (chunk: Buffer) => {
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
    waiting.set(id, { method, resolve, reject })
    write.write(`${JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) })}\0`)
  })

  const listen = (sessionId: string, method: string, heard: (m: Message) => void) => {
    const key = `${sessionId} ${method}`, set = listeners.get(key) ?? new Set()
    set.add(heard); listeners.set(key, set)
    return () => { set.delete(heard); if (!set.size) listeners.delete(key) }
  }

  const { product } = await send('Browser.getVersion', {})
  return {
    product: String(product),
    gone,
    async open() {
      // Its own context: one drawing shares no cache, storage or cookie with another.
      const { browserContextId } = await send('Target.createBrowserContext', { disposeOnDetach: true })
      const { targetId } = await send('Target.createTarget', { url: 'about:blank', browserContextId })
      const { sessionId: session } = await send('Target.attachToTarget', { targetId, flatten: true })
      const id = String(session)
      const call = (method: string, params: Json = {}) => send(method, params, id)
      return {
        call,
        async run(work, ...input) {
          const { result, exceptionDetails } = await call('Runtime.evaluate',
            { expression: `(() => { ${(work.uses ?? []).map(String).join('\n')}\nreturn (${String(work)})(...${JSON.stringify(input)}) })()`, returnByValue: true, awaitPromise: true }) as
            { result?: { value?: never }; exceptionDetails?: { text: string; exception?: { description?: string } } }
          if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text)
          return result?.value as never
        },
        once: method => new Promise((resolve, reject) => {
          const stop = listen(id, method, m => { stop(); resolve(m.params ?? {}) })
          void gone.then(() => { stop(); reject(new BrowserGone(`${method}: the browser ended`)) })
        }),
        on: (method, heard) => { listen(id, method, m => heard(m.params ?? {})) },
        async close() {
          for (const key of [...listeners.keys()]) if (key.startsWith(`${id} `)) listeners.delete(key)
          await send('Target.disposeBrowserContext', { browserContextId })
        },
      }
    },
    async close() {
      // Its profile is thrown away, so it has nothing to save. Asked to end by
      // itself on a machine with 500 programs waiting, it had not after 27 minutes.
      child.kill('SIGKILL')
      await gone
    },
  }
}
