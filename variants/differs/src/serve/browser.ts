// The browser that draws, for as long as this program runs. It is started when
// somebody needs it, and again when it has ended.
import { type Browser, startBrowser } from '../eyes/browser.ts'
import { findBrowser } from '../find-browser.ts'
import type { Answers } from '../protocol.ts'
import { reason } from '../reason.ts'
import { Refused, refuse } from './refused.ts'

export interface Eyes extends Browser {
  /** Its version, once it runs. */
  look(): Promise<string>
}

/** Text requests can still run. A drawing needs the reason the browser did not start. */
export async function greet(engine: string, eyes: Eyes): Promise<Answers['hello']> {
  try { return { engine, browser: await eyes.look() } }
  catch (problem) {
    if (!(problem instanceof Refused)) throw problem
    return { engine, none: { why: problem.why, say: problem.say } }
  }
}

const INSTALL = 'install one with "npx playwright install chromium-headless-shell", or name one'
/** In ms, until a program that has said nothing is taken for one that never will. A busy machine needs some seconds. */
const STARTING = 100_000

interface Run { readonly browser: Promise<Browser>; readonly stop: AbortController }

/**
 * Nothing starts once `ending` says so. `changed` is told when another version
 * has taken the place of the one that ran first. Which program does not start
 * is told to the log alone.
 */
export function openEyes(named: string | undefined, ending: AbortSignal, changed: () => void, patience = STARTING): Eyes {
  let running: Run | undefined, first: string | undefined
  const begin = async (stop: AbortController): Promise<Browser> => {
    ending.throwIfAborted()
    const program = await findBrowser(named)
    if (!program) {
      if (!named) return refuse('no_browser', `there is no Chromium to draw with; ${INSTALL}`)
      console.error(`there is no program ${named}`)
      return refuse('no_browser', 'the Chromium that was named to draw with is not there; name another')
    }
    let silent = false
    const late = setTimeout(() => { silent = true; stop.abort() }, patience)
    const browser = await startBrowser(program, AbortSignal.any([ending, stop.signal]))
      .catch((problem: unknown) => {
        ending.throwIfAborted()
        console.error(`${program} does not start: ${String(problem)}`)
        return silent ? refuse('browser_ended', `the browser said nothing for ${patience / 1000} s; ask again when this machine is less busy, or name another Chromium`)
          : refuse('no_browser', `the browser does not start: ${reason(problem)}; ${INSTALL}`)
      })
      .finally(() => { clearTimeout(late) })
    first ??= browser.product
    if (browser.product === first) return browser
    await browser.close()
    changed()
    return refuse('browser_ended', `the browser was replaced: ${browser.product} is here instead of ${first}; ask again`)
  }
  const now = (): Promise<Browser> => {
    if (running) return running.browser
    const stop = new AbortController(), mine = running = { browser: begin(stop), stop }
    const forget = () => { if (running === mine) running = undefined }
    mine.browser.then(browser => browser.gone.then(forget), forget)
    return mine.browser
  }
  return {
    get product() { return first ?? '' },
    look: async () => (await now()).product,
    open: async () => (await now()).open(),
    // One that did not start has none. Whoever asked for it is told why.
    programs: async () => (await running?.browser.catch(() => undefined))?.programs() ?? [],
    // One that is still starting is stopped, too.
    async close() { const now = running; now?.stop.abort(); await now?.browser.then(b => b.close(), () => undefined) },
    get gone() { return running?.browser.then(b => b.gone) ?? Promise.resolve() },
  }
}
