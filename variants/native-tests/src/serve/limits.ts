// A drawing may take so much work and memory, and no more. One that goes past
// that ends with its browser, and the next one gets a new browser.
import { execFile } from 'node:child_process'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import { PAGES } from '../crew.ts'
import { type Browser, BrowserGone } from '../eyes/browser.ts'
import type { Why } from '../protocol.ts'
import { Refused } from './refused.ts'

export interface Limits {
  /** Of the processor's time. By the clock, a busy machine would make a common page look heavy. */
  readonly work: number
  readonly megabytes: number
  /** By the clock, for a browser that no longer does anything. On a machine that is busy enough a common page takes as long. */
  readonly seconds: number
}
// An essay of 14,000 px at two widths takes 5 s of work, and 28 s by the clock
// on a machine with 900 programs waiting. A common page holds 600 MB. An SVG
// that uses itself ten times over, nine levels deep, asks for 1 GB a second.
// Each page may hold as much as one that is open alone, whatever is beside it.
const DRAWING: Limits = { work: 60, megabytes: 3_000 * PAGES, seconds: 300 }
const EVERY = 1000

const run = promisify(execFile)
const UNITS = [1, 60, 3600, 86_400]
/** `0:01.23` on macOS, `1-02:03:04` on Linux. */
export const secondsIn = (time: string): number => time.split(/[-:]/).reverse().reduce((sum, part, i) => sum + Number(part) * UNITS[i]!, 0)

async function weigh(programs: readonly number[]) {
  // It ends with 1 when none of them is there any more.
  const { stdout } = await run('ps', ['-o', 'pid=,rss=,time=', '-p', programs.join(',')]).catch((problem: { code?: unknown }) => { if (problem.code === 1) return { stdout: '' }; throw problem })
  const rows = stdout.split('\n').filter(row => row.trim()).map(row => row.trim().split(/\s+/))
  return { megabytes: rows.reduce((sum, [, kilobytes]) => sum + Number(kilobytes), 0) / 1024, worked: new Map(rows.map(([program, , time]) => [program!, secondsIn(time!)])) }
}

/** What the work does beside its browser, such as cutting fonts, is to end when `over` says so. */
export async function within<T>(browser: Browser, work: (over: AbortSignal) => Promise<T>, limits: Limits = DRAWING): Promise<T> {
  let working = true, told = false, stopped: Refused | undefined
  const over = new AbortController()
  let closing: Promise<void> | undefined
  const stop = (why: Why, say: string) => {
    if (!working || stopped) return
    stopped = new Refused(why, [say])
    over.abort()
    closing = browser.close().catch((problem: unknown) => {
      console.error(`the browser could not be closed: ${String(problem)}`)
    })
  }
  const clock = setTimeout(() => stop('browser_ended', `the page was not drawn within ${limits.seconds} s; ask again when this machine is less busy`), limits.seconds * 1000)
  const watch = async () => {
    // The browser drew other pages before this one.
    let before: ReadonlyMap<string, number> | undefined
    for (;;) {
      await pause(EVERY, undefined, { ref: false })
      if (!working || stopped) return
      const now = await browser.programs().then(programs => (programs.length ? weigh(programs) : undefined))
        .catch((problem: unknown) => {
          // Its browser can end while it is being weighed. Then the drawing tells of that.
          if (told || problem instanceof BrowserGone) return
          console.error(`what a drawing takes cannot be weighed: ${String(problem)}`); told = true
        })
      if (!now) continue
      const { megabytes, worked } = now
      before ??= worked
      const spent = [...worked].reduce((sum, [program, seconds]) => sum + seconds - (before!.get(program) ?? 0), 0)
      if (megabytes > limits.megabytes) stop('too_heavy', `the page took ${Math.round(megabytes)} MB of memory, and a drawing may take ${limits.megabytes}`)
      if (spent > limits.work) stop('too_heavy', `the page took more than ${limits.work} s of the processor's time to draw`)
    }
  }
  void watch()
  try {
    const answer = await work(over.signal)
    if (stopped) throw stopped
    return answer
  }
  catch (problem) { throw stopped ?? problem }
  finally { working = false; clearTimeout(clock); await closing }
}
