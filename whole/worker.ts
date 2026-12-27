// The worker of Design Studio, called as masc calls it: one JSON object a line
// over stdio. And the programs that it starts, for whoever wants to stop one.
import { isUtf8 } from 'node:buffer'
import { execFileSync, spawn } from 'node:child_process'
import { createWriteStream } from 'node:fs'
import { setTimeout as pause } from 'node:timers/promises'

/** All that masc lets through of its own environment, as browser_addon_environment.ml has it. */
const LET_THROUGH = new Set([
  'PATH', 'HOME', 'TMPDIR', 'TMP', 'TEMP', 'USER', 'LOGNAME', 'LANG', 'LC_ALL', 'LC_CTYPE', 'TZ', 'EIO_BACKEND',
  'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_CACHE_HOME', 'XDG_RUNTIME_DIR', 'MASC_BASE_PATH_LEASE_DIR',
  'DISPLAY', 'WAYLAND_DISPLAY', 'XAUTHORITY', 'SSL_CERT_FILE', 'SSL_CERT_DIR', 'FONTCONFIG_FILE', 'FONTCONFIG_PATH',
])

/** In seconds. The worker itself gives up on its engine long before. */
const LONGEST = 300
const END = '\n'.charCodeAt(0)

interface Message { readonly id?: number; readonly result?: unknown; readonly error?: { readonly message: string } }
interface Waiting { hear(message: Message): void; lose(why: string): void }

export interface Worker {
  readonly pid: number | undefined
  /** How it ended, once it has. */
  readonly over: Promise<string>
  /** What it sent that is no answer to a question. */
  readonly odd: readonly string[]
  isOver(): boolean
  ask(method: string, params: object): Promise<{ readonly result: unknown; readonly seconds: number }>
  tell(method: string): void
  /** Closes its input, as masc does. */
  hangUp(): void
}

export interface Start {
  /** The folder of the package. masc starts the worker in it. */
  readonly folder: string
  readonly env: Readonly<Record<string, string>>
  /** The file that takes what it writes beside its answers. */
  readonly log: string
}

export function startWorker(program: string, options: readonly string[], { folder, env, log }: Start): Worker {
  const given = Object.entries({ ...process.env, ...env }).filter(([name]) => LET_THROUGH.has(name))
  const child = spawn(program, ['design-studio', ...options], { cwd: folder, env: Object.fromEntries(given), stdio: ['pipe', 'pipe', 'pipe'] })
  const waiting = new Map<number, Waiting>(), odd: string[] = [], parts: Buffer[] = []
  let asked = 0, how: string | undefined
  child.stderr.pipe(createWriteStream(log, { flags: 'a' }))
  // Writing to one that has ended fails. Whoever waits is told by its end.
  child.stdin.on('error', () => undefined)

  const hear = (line: Buffer) => {
    const text = line.toString('utf8')
    if (!isUtf8(line)) odd.push(`a line that is not UTF-8: ${text.slice(0, 300)}`)
    let message: Message
    try { message = JSON.parse(text) as Message } catch { odd.push(`a line that is not JSON: ${text.slice(0, 300)}`); return }
    const one = message.id === undefined ? undefined : waiting.get(message.id)
    if (one) one.hear(message)
    else odd.push(`a line that answers nothing: ${text.slice(0, 300)}`)
  }
  // A line ends at "\n" alone: the worker writes U+2028 as it is.
  child.stdout.on('data', (chunk: Buffer) => {
    let from = 0
    for (let at = chunk.indexOf(END); at >= 0; at = chunk.indexOf(END, from)) {
      parts.push(chunk.subarray(from, at))
      hear(Buffer.concat(parts.splice(0)))
      from = at + 1
    }
    if (from < chunk.length) parts.push(chunk.subarray(from))
  })

  const over = new Promise<string>(resolve => {
    const end = (why: string) => {
      if (how !== undefined) return
      how = why
      for (const one of [...waiting.values()]) one.lose(`the worker ended (${why})`)
      resolve(why)
    }
    // What it still said before it ended is read first.
    const read = new Promise<void>(done => { child.stdout.once('close', done) })
    child.once('exit', (code, signal) => { void read.then(() => end(signal ?? `exit ${code}`)) })
    child.once('error', problem => { if (child.pid === undefined) end(problem.message) })
  })

  const send = (message: object) => { child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', ...message })}\n`) }
  return {
    pid: child.pid, over, odd,
    isOver: () => how !== undefined,
    ask: (method, params) => new Promise((resolve, reject) => {
      if (how !== undefined) { reject(new Error(`the worker has ended (${how})`)); return }
      const id = ++asked, from = performance.now()
      const late = setTimeout(() => done(() => reject(new Error(`${method}: no answer in ${LONGEST} s`))), LONGEST * 1000)
      const done = (then: () => void) => { clearTimeout(late); waiting.delete(id); then() }
      waiting.set(id, {
        hear: ({ result, error }) => done(() => (error ? reject(new Error(`${method}: ${error.message}`)) : resolve({ result, seconds: (performance.now() - from) / 1000 }))),
        lose: why => done(() => reject(new Error(why))),
      })
      send({ id, method, params })
    }),
    tell: method => send({ method }),
    hangUp: () => { child.stdin.end() },
  }
}

// -- The programs on this machine. --

export interface Program { readonly pid: number; readonly parent: number; readonly command: string }

function programs(): Program[] {
  const rows = execFileSync('ps', ['-A', '-ww', '-o', 'pid=', '-o', 'ppid=', '-o', 'args='], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 })
  return rows.split('\n').flatMap(row => {
    const [, pid, parent, command] = /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(row) ?? []
    return pid && parent && command ? [{ pid: Number(pid), parent: Number(parent), command }] : []
  })
}

/** Those that a program started, and those that they started. */
export function under(pid: number, all = programs()): Program[] {
  return all.filter(p => p.parent === pid).flatMap(p => [p, ...under(p.pid, all)])
}

const engineOf = (worker: Worker, all: readonly Program[]) => worker.pid === undefined ? undefined : under(worker.pid, [...all]).find(p => p.command.includes('/engine/engine.mjs'))
/** The browser itself, and none of the programs that it is made of. */
const browserUnder = (engine: Program, all: readonly Program[]) => under(engine.pid, [...all]).find(p => p.command.includes('--user-data-dir=') && !p.command.includes('--type='))

export interface Running { readonly engine: Program; readonly browser: Program | undefined }

export function running(worker: Worker): Running | undefined {
  const all = programs(), engine = engineOf(worker, all)
  return engine && { engine, browser: browserUnder(engine, all) }
}

/** Waits until something is found, and gives up after some seconds. */
export async function until<T>(find: () => T | undefined, seconds: number): Promise<T | undefined> {
  for (const end = Date.now() + seconds * 1000; ;) {
    const found = find()
    if (found !== undefined || Date.now() > end) return found
    await pause(50)
  }
}

/** Waits until none of these is there any more. Those that stay are returned. */
export async function staying(some: readonly Program[], seconds: number): Promise<readonly Program[]> {
  // A number can go to another program by then.
  const same = (p: Program) => `${p.pid} ${p.command}`
  const still = () => { const now = new Set(programs().map(same)); return some.filter(p => now.has(same(p))) }
  await until(() => (still().length ? undefined : true), seconds)
  return still()
}
