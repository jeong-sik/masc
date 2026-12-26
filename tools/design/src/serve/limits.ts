// A drawing may take so much time and memory, and no more. One that goes past
// that ends with its browser, and the next one gets a new browser.
import { execFile } from 'node:child_process'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import type { Browser } from '../eyes/browser.ts'
import { Refused } from './refused.ts'

export interface Limits { readonly seconds: number; readonly megabytes: number }
// A page of 20,000 elements takes 36 s on a machine with 700 programs waiting,
// and a common one 600 MB. An SVG that draws itself ten times over, nine times
// in a row, asks for a gigabyte a second.
const DRAWING: Limits = { seconds: 60, megabytes: 3_000 }
const EVERY = 250

const run = promisify(execFile)
async function megabytes(programs: readonly number[]): Promise<number> {
  const { stdout } = await run('ps', ['-o', 'rss=', '-p', programs.join(',')])
  return stdout.split('\n').reduce((sum, kilobytes) => sum + Number(kilobytes), 0) / 1024
}

export async function within<T>(browser: Browser, work: () => Promise<T>, limits: Limits = DRAWING): Promise<T> {
  let working = true, stopped: string | undefined
  const stop = (why: string) => { if (working && !stopped) { stopped = why; void browser.close() } }
  const clock = setTimeout(() => stop(`the page was not drawn within ${limits.seconds} s`), limits.seconds * 1000)
  const watch = async () => {
    while (working && !stopped) {
      const programs = await browser.programs(), held = programs.length ? await megabytes(programs) : 0
      if (held > limits.megabytes) stop(`the page took ${Math.round(held)} MB of memory, and a drawing may take ${limits.megabytes}`)
      await pause(EVERY)
    }
  }
  const watching = watch()
  // Its browser can end while it is being weighed. Then the drawing tells of that.
  watching.catch(() => undefined)
  try { return await work() }
  catch (problem) { throw stopped ? new Refused('too_heavy', [stopped]) : problem }
  finally { working = false; clearTimeout(clock) }
}
