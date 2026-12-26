/**
 * Text that was typed and not sent, and edits that were not saved, last as long as the signed-in session. A screen is
 * unmounted whenever the address changes, so a module outside the screen holds them and coming back shows them again.
 */

import { sessionEpoch } from './auth'

/**
 * Says what a module holds. It is forgotten when the session changes, and the browser asks before a reload or a closed
 * tab loses it.
 */
export function holdUnsaved({ isHeld, forget }: {
  readonly isHeld: () => boolean
  readonly forget: () => void
}): void {
  sessionEpoch.subscribe(forget)
  window.addEventListener('beforeunload', (event) => {
    if (!isHeld()) return
    event.preventDefault()
    event.returnValue = ''
  })
}
