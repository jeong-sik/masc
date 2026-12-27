// The installed masc in surroundings of its own: a home, a workspace that nobody
// has used, and a port that is free. Nothing of the machine's user goes in.
import { type ChildProcess, spawn } from 'node:child_process'
import { appendFileSync, copyFileSync, createWriteStream, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:net'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { hide, out, prefix, say, seconds } from './journal.ts'

const room = mkdtempSync(join(homedir(), 'first-use-'))
const home = join(room, 'home')
/** The workspace. The accounts lie under the home, which must not be in it. */
export const base = join(room, 'MASC')
const folder = (path: string): string => { mkdirSync(path, { recursive: true, mode: 0o700 }); return path }

const kept = (names: readonly string[]) => Object.fromEntries(names.flatMap(name => process.env[name] === undefined ? [] : [[name, process.env[name]!]]))
const env: Readonly<Record<string, string>> = {
  ...kept(['PATH', 'LANG', 'LC_ALL', 'DOCKER_HOST', 'LD_LIBRARY_PATH']),
  // No TMPDIR, as on most computers with Linux. too-long.ts tells what a long one does.
  HOME: folder(home),
  XDG_CONFIG_HOME: folder(join(home, 'config')), XDG_CACHE_HOME: folder(join(home, 'cache')),
  XDG_DATA_HOME: folder(join(home, 'data')), XDG_STATE_HOME: folder(join(home, 'state')),
  MASC_OTEL_ENABLED: '0', MASC_KEEPER_AUTONOMOUS_ENABLED: 'true',
}

const program = join(prefix, 'masc')
const LONGEST_COMMAND_MS = 120_000

export interface Ran { readonly code: number | null; readonly stdout: string; readonly stderr: string }

/** Runs a command of masc as a person types it, and writes down what it said. */
export async function masc(...args: readonly string[]): Promise<Ran> {
  const from = performance.now()
  const child = spawn(program, args, { cwd: room, env, stdio: ['ignore', 'pipe', 'pipe'], timeout: LONGEST_COMMAND_MS })
  let stdout = '', stderr = ''
  child.stdout.setEncoding('utf8').on('data', (text: string) => { stdout += text })
  child.stderr.setEncoding('utf8').on('data', (text: string) => { stderr += text })
  const code = await new Promise<number | null>((done, fail) => { child.on('error', fail); child.on('close', done) })
  appendFileSync(join(out, 'commands.txt'), `$ masc ${args.join(' ')}\n${stdout}${stderr}[${code}, ${seconds(from)}]\n\n`)
  return { code, stdout, stderr }
}

/** The same, for a command that has to work. */
export async function works(...args: readonly string[]): Promise<Ran> {
  const ran = await masc(...args)
  if (ran.code !== 0) throw new Error(`masc ${args[0]} ends with ${ran.code}: ${(ran.stderr || ran.stdout).trim().slice(-400)}`)
  return ran
}

const freePort = (): Promise<number> => new Promise((done, fail) => {
  const probe = createServer().on('error', fail).listen(0, '127.0.0.1', () => {
    const at = probe.address()
    probe.close(() => (typeof at === 'object' && at !== null ? done(at.port) : fail(new Error('no port'))))
  })
})

export const port = await freePort()
export const origin = `http://127.0.0.1:${port}`

let server: ChildProcess | undefined, starts = 0
const LONGEST_START_MS = 180_000, LONGEST_END_MS = 40_000

/** Starts the server, and comes back when it takes requests. */
export async function start(): Promise<void> {
  const from = performance.now(), log = join(room, `server-${++starts}.log`)
  const child = server = spawn(program, ['start', '--base-path', base, '--host', '127.0.0.1', '--port', String(port)], { cwd: room, env, stdio: ['ignore', 'pipe', 'pipe'], detached: true })
  const file = createWriteStream(log)
  child.stdout?.pipe(file, { end: false })
  child.stderr?.pipe(file, { end: false })
  for (;;) {
    if (child.exitCode !== null) throw new Error(`the server ended with ${child.exitCode}: ${readFileSync(log, 'utf8').slice(-600)}`)
    if (performance.now() - from > LONGEST_START_MS) throw new Error('the server does not get ready')
    const ready = await fetch(`${origin}/health/ready`).then(answer => answer.ok, () => false)
    if (ready) break
    await pause(200)
  }
  say(`  ${seconds(from).padStart(8)}  the server takes requests`)
}

/** Ends the server as its operator does, and keeps its log. */
export async function stop(): Promise<void> {
  const child = server, log = `server-${starts}.log`
  if (child?.pid !== undefined && child.exitCode === null) {
    const from = performance.now(), over = new Promise<number | null>(done => { child.once('exit', done) })
    process.kill(-child.pid, 'SIGTERM')
    const how = await Promise.race([over, pause(LONGEST_END_MS).then(() => 'late' as const)])
    if (how === 'late') process.kill(-child.pid, 'SIGKILL')
    say(`  ${seconds(from).padStart(8)}  the server ends${how === 'late' ? ' only when it is killed' : `, with ${how}`}`)
  }
  // One that ended by itself has the more to tell.
  if (existsSync(join(room, log))) copyFileSync(join(room, log), join(out, log))
}

export const config = (...path: readonly string[]): string => join(base, '.masc', 'config', ...path)
export const write = (path: string, text: string): void => { writeFileSync(path, text) }

/** The key of the person at this computer. The other windows of the walk sign in with it. */
export function operatorKey(): string {
  const file = join(base, '.masc/auth/local-operator.key')
  if (!existsSync(file)) throw new Error('the server wrote no key for the operator')
  const key = readFileSync(file, 'utf8').trim()
  hide(key)
  return key
}

/** The link that `masc dashboard` prints when no browser opens. It works once. */
export async function signInLink(): Promise<string> {
  const { stdout } = await works('dashboard', '--base-path', base, '--port', String(port))
  const link = /https?:\/\/\S+/.exec(stdout)?.[0]
  if (link === undefined) throw new Error('masc dashboard prints no link')
  hide(new URL(link).hash.slice(1))
  return link
}
