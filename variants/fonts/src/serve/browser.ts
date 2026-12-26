// The browser that draws, for as long as this program runs. It is started when
// somebody needs it, and again when it has ended.
import { type Browser, startBrowser } from '../eyes/browser.ts'
import { findBrowser } from '../find-browser.ts'
import { refuse } from './refused.ts'

export interface Eyes extends Browser {
  /** Its version, once it runs. */
  look(): Promise<string>
}

/** How long a starting browser has to answer Browser.getVersion before startup is aborted. */
export const START_TIMEOUT_MS = 30_000

const INSTALL = 'install one with "npx playwright install chromium-headless-shell", or name one'
const reason = (problem: unknown) => (problem instanceof Error ? problem.message : String(problem))

/** `changed` is told when another version has taken the place of the one that ran first. */
export function openEyes(named: string | undefined, ending: AbortSignal, changed: () => void, startTimeoutMs = START_TIMEOUT_MS): Eyes {
  let running: Promise<Browser> | undefined, starting: AbortController | undefined, first: string | undefined
  const begin = async (cancel: AbortController): Promise<Browser> => {
    if (ending.aborted || cancel.signal.aborted) return refuse('browser_ended', 'the engine is ending; ask again')
    const program = await findBrowser(named) ?? refuse('no_browser', named ? `there is no program ${named} to draw with` : `there is no Chromium to draw with; ${INSTALL}`)
    if (ending.aborted || cancel.signal.aborted) return refuse('browser_ended', 'the browser was stopped while starting; ask again')
    const signal = AbortSignal.any([ending, cancel.signal])
    const browser = await startBrowser(program, signal, startTimeoutMs).catch(problem => {
      if (ending.aborted || cancel.signal.aborted) return refuse('browser_ended', 'the browser was stopped while starting; ask again')
      return refuse('no_browser', `${program} does not start: ${reason(problem)}; ${INSTALL}`)
    })
    if (ending.aborted || cancel.signal.aborted) {
      await browser.close().catch(() => undefined)
      return refuse('browser_ended', 'the browser was stopped while starting; ask again')
    }
    first ??= browser.product
    if (browser.product === first) return browser
    await browser.close().catch(() => undefined)
    changed()
    return refuse('browser_ended', `the browser was replaced: ${browser.product} is here instead of ${first}; ask again`)
  }
  const now = (): Promise<Browser> => {
    if (running) return running
    const cancel = new AbortController()
    starting = cancel
    const mine = running = begin(cancel)
    const forget = () => { if (running === mine) running = undefined; if (starting === cancel) starting = undefined }
    mine.then(browser => {
      if (starting === cancel) starting = undefined
      void browser.gone.then(forget)
    }, forget)
    return mine
  }
  return {
    get product() { return first ?? '' },
    look: async () => (await now()).product,
    open: async () => (await now()).open(),
    programs: async () => {
      if (!running || starting) return []
      return (await running.catch(() => undefined))?.programs() ?? []
    },
    async close() {
      const current = running
      const cancel = starting
      starting = undefined
      cancel?.abort()
      if (!current) return
      const browser = await current.catch(() => undefined)
      if (browser) await browser.close().catch(() => undefined)
    },
    get gone() { return running ? running.then(b => b.gone, () => undefined) : Promise.resolve() },
  }
}
