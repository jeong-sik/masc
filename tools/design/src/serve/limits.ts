// A drawing may take so much work and memory, and no more. One that goes past
// that ends with its browser, and the next one gets a new browser.
import { execFile } from 'node:child_process'
import { clearTimeout, setTimeout } from 'node:timers'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import { type Browser, BrowserGone } from '../eyes/browser.ts'
import { Refused } from './refused.ts'

export interface Limits {
  /** Of the processor's time. By the clock, a busy machine would make a common page look heavy. */
  readonly work: number
  readonly megabytes: number
  /** By the clock, for a browser that no longer does anything. */
  readonly seconds: number
}
// An essay of 14,000 px at two widths takes 5 s of work, and 28 s by the clock
// on a machine with 900 programs waiting. A common page holds 600 MB. An SVG
// that uses itself ten times over, nine levels deep, asks for 1 GB a second.
const DRAWING: Limits = { work: 60, megabytes: 3_000, seconds: 300 }
const EVERY = 1000

const run = promisify(execFile)
const UNITS = [1, 60, 3600, 86_400]
/** `0:01.23` on macOS, `1-02:03:04` on Linux. */
export const secondsIn = (time: string): number => time.split(/[-:]/).reverse().reduce((sum, part, i) => sum + Number(part) * UNITS[i]!, 0)

async function weigh(programs: readonly number[]) {
  const rows = (await run('ps', ['-o', 'pid=,rss=,time=', '-p', programs.join(',')])).stdout.trim().split('\n').map(row => row.trim().split(/\s+/))
  return { megabytes: rows.reduce((sum, [, kilobytes]) => sum + Number(kilobytes), 0) / 1024, worked: new Map(rows.map(([program, , time]) => [program!, secondsIn(time!)])) }
}

export async function within<T>(browser: Browser, work: () => Promise<T>, limits: Limits = DRAWING): Promise<T> {
  let working = true, stopped: string | undefined
  const stop = (why: string) => { if (working && !stopped) { stopped = why; void browser.close().catch(() => undefined) } }
  const clock = setTimeout(() => stop(`the page was not drawn within ${limits.seconds} s`), limits.seconds * 1000)
  clock.unref()
  const watch = async () => {
    // The browser drew other pages before this one.
    let before: ReadonlyMap<string, number> | undefined
    for (;;) {
      await pause(EVERY, undefined, { ref: false })
      if (!working || stopped) return
      let programs: number[]
      try { programs = await browser.programs() }
      catch (problem) { if (problem instanceof BrowserGone) return; continue }
      if (!programs.length) continue
      let sample: Awaited<ReturnType<typeof weigh>>
      try { sample = await weigh(programs) }
      catch (problem) {
        if (problem instanceof Error && 'code' in problem && problem.code === 'ENOENT') return
        continue
      }
      const { megabytes, worked } = sample
      before ??= worked
      const spent = [...worked].reduce((sum, [program, seconds]) => sum + seconds - (before!.get(program) ?? 0), 0)
      if (megabytes > limits.megabytes) stop(`the page took ${Math.round(megabytes)} MB of memory, and a drawing may take ${limits.megabytes}`)
      if (spent > limits.work) stop(`the page took more than ${limits.work} s of the processor's time to draw`)
    }
  }
  // Its browser can end while it is being weighed. Then the drawing tells of that.
  void watch().catch(() => undefined)
  try { return await work() }
  catch (problem) { throw stopped ? new Refused('too_heavy', [stopped]) : problem }
  finally { working = false; clearTimeout(clock) }
}
