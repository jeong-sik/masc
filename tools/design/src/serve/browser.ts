// The browser that draws, for as long as this program runs. It is started when
// somebody needs it, and again when it has ended.
import { type Browser, startBrowser } from '../eyes/browser.ts'
import { findBrowser } from '../find-browser.ts'
import { refuse } from './refused.ts'

export interface Eyes extends Browser {
  /** Its version, once it runs. */
  look(): Promise<string>
}

const INSTALL = 'install one with "npx playwright install chromium-headless-shell", or name one'
const reason = (problem: unknown) => (problem instanceof Error ? problem.message : String(problem))

/** `changed` is told when another version has taken the place of the one that ran first. */
export function openEyes(named: string | undefined, ending: AbortSignal, changed: () => void): Eyes {
  let running: Promise<Browser> | undefined, first: string | undefined
  const begin = async (): Promise<Browser> => {
    const program = await findBrowser(named) ?? refuse('no_browser', named ? `there is no program ${named} to draw with` : `there is no Chromium to draw with; ${INSTALL}`)
    const browser = await startBrowser(program, ending).catch(problem => refuse('no_browser', `${program} does not start: ${reason(problem)}; ${INSTALL}`))
    first ??= browser.product
    if (browser.product === first) return browser
    await browser.close()
    changed()
    return refuse('browser_ended', `the browser was replaced: ${browser.product} is here instead of ${first}; ask again`)
  }
  const now = (): Promise<Browser> => {
    if (running) return running
    const mine = running = begin()
    const forget = () => { if (running === mine) running = undefined }
    mine.then(browser => browser.gone.then(forget), forget)
    return mine
  }
  return {
    get product() { return first ?? '' },
    look: async () => (await now()).product,
    open: async () => (await now()).open(),
    programs: async () => (await running)?.programs() ?? [],
    async close() { await (await running)?.close() },
    get gone() { return running?.then(b => b.gone) ?? Promise.resolve() },
  }
}
