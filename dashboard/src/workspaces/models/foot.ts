/**
 * The foot of the screen: that something is on its way, what was just saved with the way back, and what became of a
 * change that no card stands for, such as a limit for all orders, or an account that was not connected.
 */

import { html } from '../../lib/html'
import { ConnectNote } from './connect/connect-window'
import { CardNote } from './save-note'
import { UndoBar } from './undo-bar'

/** States on the screen how much of its foot is taken, so that an open editor and its buttons stand clear of it. */
function keepClear(lines: HTMLElement | null) {
  const foot = lines?.parentElement
  const screen = foot?.closest<HTMLElement>('.mdl')
  if (!lines || !foot || !screen) return undefined
  const observer = new ResizeObserver(() => {
    const taken = lines.offsetHeight === 0 ? 0 : foot.getBoundingClientRect().bottom - lines.getBoundingClientRect().top
    screen.style.setProperty('--mdl-foot', `${taken}px`)
  })
  observer.observe(lines)
  return () => {
    observer.disconnect()
    screen.style.removeProperty('--mdl-foot')
  }
}

export function Foot() {
  return html`
    <div className="mdl-foot">
      <div ref=${keepClear} className="mdl-foot-lines"><${CardNote} spot="foot" /><${ConnectNote} /><${UndoBar} hasWayBack=${true} /></div>
    </div>
  `
}
