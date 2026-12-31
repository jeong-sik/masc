// A script's side of the connection. It starts the browser when none runs.
import { spawn } from 'node:child_process'
import { mkdir, open, readFile, rm, writeFile } from 'node:fs/promises'
import { type Socket, connect as dial } from 'node:net'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { type Json, SdkError, fromWire } from './errors.ts'
import type { Home } from './place.ts'
import type { Message } from './protocol.ts'
import { type Asked, type Told, lines } from './wire.ts'

/** A script's connection to the process that holds the browser. */
export interface Line {
  call: (method: string, args: Json[]) => Promise<Json | undefined>
  /** Sends a message of the DevTools protocol, which is JSON already. */
  speak: (message: string) => void
  /** What comes without being asked for: the browser's messages, and why one was not sent. */
  hear: (listener: (told: Exclude<Told, { id: number }>) => void) => void
  close: () => void
  /** Waits for that process to end. Nothing else but an open call keeps a script alive for this connection. */
  ended: () => Promise<void>
  /** Settles once that process has ended. Waiting for it keeps no script alive. */
  over: Promise<void>
}

/** The socket at the path, or nothing when no process listens there. */
export const reach = (path: string) => new Promise<Socket | undefined>((resolve, reject) => {
  const socket = dial(path)
  socket.once('connect', () => { resolve(socket) })
  socket.once('error', (error: NodeJS.ErrnoException) => { if (error.code === 'ENOENT' || error.code === 'ECONNREFUSED') resolve(undefined); else reject(error) })
})

/** The most that sun_path holds on macOS, without its closing NUL. */
const SOCKET_PATH_BYTES = 103
const START_MS = 30_000
const runs = (program: number) => { try { process.kill(program, 0); return true } catch (error) { return (error as NodeJS.ErrnoException).code === 'EPERM' } }

/** Starts the browser's process, which outlives this one. */
async function start(place: Home, host: string[]): Promise<void> {
  const log = await open(join(place.folder, 'log'), 'a', 0o600)
  try {
    const child = spawn(process.execPath, host, { detached: true, stdio: ['ignore', log.fd, log.fd, 'ipc'], serialization: 'json' })
    const answered = new Promise<void>((resolve, reject) => {
      const slow = setTimeout(() => { child.kill(); reject(new SdkError(`the browser did not start within ${START_MS}ms`)) }, START_MS)
      const settle = (done: () => void) => { clearTimeout(slow); child.removeAllListeners(); done() }
      child.once('message', (said: { ready?: boolean; error?: string }) => { settle(() => { if (said.ready) resolve(); else reject(new SdkError(said.error ?? 'the browser did not start')) }) })
      child.once('error', error => { settle(() => { reject(error) }) })
      child.once('exit', code => { settle(() => { reject(new SdkError(`the browser's process ended at its start (${code ?? 'signal'}); see ${join(place.folder, 'log')}`)) }) })
    })
    answered.catch(() => undefined)
    // masc stops a script that takes too long, and the browser goes on
    // starting. The next script waits for it by this number.
    if (child.pid !== undefined) await writeFile(place.starting, String(child.pid))
    await answered
    child.disconnect()
    child.unref()
  } finally { await log.close() }
}

/** The socket of the running browser. One caller starts it and the others wait for that. */
async function socketOf(place: Home, host: string[]): Promise<Socket> {
  if (Buffer.byteLength(place.socket) > SOCKET_PATH_BYTES) throw new SdkError(`the socket path ${place.socket} is longer than ${SOCKET_PATH_BYTES} bytes; choose a shorter --home`)
  const running = await reach(place.socket)
  if (running) return running
  await mkdir(place.folder, { recursive: true, mode: 0o700 })
  const until = Date.now() + START_MS
  while (Date.now() < until) {
    const mine = await open(place.starting, 'wx', 0o600).catch((error: NodeJS.ErrnoException) => { if (error.code === 'EEXIST') return undefined; throw error })
    if (mine) {
      try {
        await mine.writeFile(String(process.pid))
        if (!await reach(place.socket).then(socket => { socket?.destroy(); return socket !== undefined })) await start(place, host)
      } finally { await mine.close(); await rm(place.starting, { force: true }) }
    } else {
      const holder = Number(await readFile(place.starting, 'utf8').catch(() => ''))
      if (holder > 0 && !runs(holder)) await rm(place.starting, { force: true })
      else await pause(50)
    }
    const started = await reach(place.socket)
    if (started) return started
  }
  throw new SdkError(`no browser answered at ${place.socket} within ${START_MS}ms`)
}

/** The running browser. One whose program was replaced since it started ends first, so that an update reaches it. */
export async function connect(place: Home, host: string[]): Promise<Line> {
  const running = over(await socketOf(place, host))
  if (!await running.call('stepAside', [])) return running
  await running.ended()
  return over(await socketOf(place, host))
}
export function over(socket: Socket): Line {
  const waiting = new Map<number, { resolve: (value: Json | undefined) => void; reject: (error: Error) => void }>()
  let next = 1, gone = false, listener: Parameters<Line['hear']>[0] | undefined
  const write = (asked: Asked) => { socket.write(JSON.stringify(asked) + '\n') }
  lines(socket, line => {
    const answer = JSON.parse(line) as Told
    if (!('id' in answer)) { listener?.(answer); return }
    const asked = waiting.get(answer.id)
    waiting.delete(answer.id)
    if (waiting.size === 0) socket.unref()
    if (answer.ok) asked?.resolve(answer.value); else asked?.reject(fromWire(answer.error))
  })
  socket.on('error', () => undefined)
  const ended = new Promise<void>(resolve => { socket.once('close', () => { resolve() }) })
  socket.once('close', () => {
    gone = true
    const message = 'the browser ended before it answered', code = 'EGO_BROWSER_UNAVAILABLE'
    for (const { reject } of waiting.values()) reject(new SdkError(message, code))
    waiting.clear()
    listener?.({ refused: { message, code } })
  })
  return {
    call: (method, args) => new Promise((resolve, reject) => {
      if (gone) { reject(new SdkError('the browser has ended', 'EGO_BROWSER_UNAVAILABLE')); return }
      const id = next++
      waiting.set(id, { resolve, reject })
      socket.ref()
      write({ id, method, args })
    }),
    speak: message => {
      if (gone) throw new SdkError('the browser has ended', 'EGO_BROWSER_UNAVAILABLE')
      write({ cdp: JSON.parse(message) as Message })
    },
    hear: heard => { listener = heard },
    ended: () => { socket.ref(); return ended },
    over: ended,
    close: () => { socket.end() },
  }
}
