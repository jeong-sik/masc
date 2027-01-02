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
  // An empty foot is told from what the observer brings, without measuring. While a stylesheet is on its way WebKit has
  // laid nothing out and brings 0x0. Measuring then lays the screen out, the lines change size inside this callback, and
  // the browser reports a ResizeObserver loop.
  const observer = new ResizeObserver(entries => {
    const empty = entries.every(({ contentRect }) => contentRect.height === 0)
    const taken = empty ? 0 : foot.getBoundingClientRect().bottom - lines.getBoundingClientRect().top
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
      <div ref=${keepClear} className="mdl-foot-lines"><${CardNote} spot="foot" /><${ConnectNote} /><${UndoBar} hasWays=${true} /></div>
    </div>
  `
}
