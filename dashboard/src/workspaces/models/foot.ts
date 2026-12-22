/**
 * The foot of the screen: what became of a change that no card speaks of, and what was just saved with the way back.
 * A limit for all orders, or a Keeper that was moved, has no card of its own to say that it was not saved.
 */

import { html } from '../../lib/html'
import { hasNote } from './entries'
import { EntryNote } from './entry-note'
import { orderNamed, seatName, serviceNamed, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import type { Target } from './parts'
import { UndoBar } from './undo-bar'

/** Whether something on the screen stands for the target, and says itself what became of a change. */
function hasCard(shown: ModelSettings, target: Target): boolean {
  switch (target.kind) {
    case 'order':
    case 'order_name':
      return orderNamed(shown, target.order) !== undefined
    case 'job':
      return shown.jobs.some((job) => job.name === target.job)
    case 'seat':
      return shown.media.some((entry) => seatName(entry.seat) === target.seat)
    case 'service':
      return serviceNamed(shown, target.service) !== undefined
    case 'account':
      return shown.services.some((service) => service.accounts.some((account) => account.name === target.account))
    case 'keepers':
    case 'default':
    case 'spare':
    case 'cap':
    case 'model':
      return false
  }
}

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

export function Foot({ isReplacing }: {
  /** Whether the dialog that replaces a model is open. It says itself what became of that. */
  readonly isReplacing: boolean
}) {
  const { shown, entries } = useModels()
  const notes = entries.filter((entry) =>
    hasNote(entry) && !hasCard(shown, entry.edit.target) && !(isReplacing && entry.edit.target.kind === 'model'))
  return html`
    <div className="mdl-foot">
      <div ref=${keepClear} className="mdl-foot-lines">
        ${notes.map((entry) => html`<${EntryNote} key=${entry.id} entry=${entry} isAtFoot=${true} />`)}
        <${UndoBar} />
      </div>
    </div>
  `
}
