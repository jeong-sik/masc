// A tab behind another keeps drawing for a Keeper. A person's page must not
// be told that somebody looks at it: the site may count things as read.
import { SdkError, reason } from './errors.ts'
import type { Protocol } from './protocol.ts'
import { within } from './within.ts'

// Activation, an outstanding change and its opposite must fit in one SDK call.
export const FOCUS_MS = 4_000

export class TabFocus {
  #enabled: boolean | undefined = false
  #pending: { enabled: boolean; done: Promise<void> } | undefined

  get pending(): Promise<void> | undefined { return this.#pending?.done }

  /** Saves without a change share the outstanding request. An opposite
   * request follows it, even if the first one's outcome was unknown. */
  set(enabled: boolean, watched: Promise<string | undefined>, protocol: Protocol): void {
    const prior = this.#pending
    if (prior ? prior.enabled === enabled : this.#enabled === enabled) return
    const apply = async () => {
      this.#enabled = undefined
      const late = () => { throw new SdkError('the browser did not confirm the focus change') }
      const start = performance.now()
      const session = await within(FOCUS_MS, watched, late)
      if (session === undefined) throw new SdkError('no browser session for the focus change')
      const left = FOCUS_MS - (performance.now() - start)
      if (left <= 0) return late()
      await protocol.send('Emulation.setFocusEmulationEnabled', { enabled }, session, Math.ceil(left))
      this.#enabled = enabled
    }
    const done = prior ? prior.done.then(apply, apply) : apply()
    this.#pending = { enabled, done }
    const clear = () => { if (this.#pending?.done === done) this.#pending = undefined }
    // Also observe changes made outside a script call. After failure a later
    // save can ask again. Do not retry in a loop while a page is unresponsive.
    void done.then(clear, (error: unknown) => {
      clear()
      console.error(`a tab's focus change was not confirmed: ${reason(error)}`)
    })
  }
}
