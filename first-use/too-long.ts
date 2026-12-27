// Why Chrome did not start in the first walk. An installed Chrome on Linux makes a socket in its temporary
// folder, and a socket has a path of at most 107 letters. masc gives a worker TMPDIR/masc-USER, and the
// drawing program makes a folder in there, whose name is as long as the one here.
import { spawn } from 'node:child_process'
import { existsSync, mkdirSync } from 'node:fs'
import { mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import type { Readable, Writable } from 'node:stream'
import { setTimeout as pause } from 'node:timers/promises'
import { say } from './journal.ts'

const CHROME = '/usr/bin/google-chrome', LONGEST_START_MS = 20_000
const FLAGS = ['--headless', '--remote-debugging-pipe', '--no-first-run', '--disable-background-networking']

/** Starts Chrome as the drawing program does, with a temporary folder whose path has so many letters. */
async function starts(letters: number): Promise<void> {
  const folder = `/tmp/${'t'.repeat(letters - '/tmp/'.length)}`
  mkdirSync(folder, { recursive: true })
  const profile = await mkdtemp(join(folder, 'design-eyes-12345-'))
  const child = spawn(CHROME, [...FLAGS, `--user-data-dir=${profile}`, 'about:blank'], { env: { HOME: profile, TMPDIR: profile }, stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] })
  let complaint = ''
  child.stderr?.setEncoding('utf8').on('data', (text: string) => { complaint += text })
  const ended = new Promise<string>(done => { child.once('error', problem => { done(problem.message) }); child.once('close', (code, signal) => { done(`ends with ${signal ?? code}`) }) })
  const answers = new Promise<string>(done => { (child.stdio[4] as Readable).once('data', () => { done('starts') }) })
  const ask = child.stdio[3] as Writable
  ask.on('error', () => undefined)
  ask.write(`${JSON.stringify({ id: 1, method: 'Browser.getVersion' })}\0`)
  const how = await Promise.race([answers, ended, pause(LONGEST_START_MS, 'says nothing', { ref: false })])
  say(`  a folder of ${letters} letters: Chrome ${how}`)
  if (how !== 'starts') for (const line of complaint.split('\n').filter(one => one.trim() !== '').slice(0, 6)) say(`    | ${line.slice(0, 300)}`)
  child.kill('SIGKILL')
  await ended
  await rm(folder, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 })
}

export async function tooLong(): Promise<void> {
  if (!existsSync(CHROME)) { say(`  there is no ${CHROME} here`); return }
  for (const letters of [14, 41, 43]) await starts(letters)
}
