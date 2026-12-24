/** The orders to choose from, one press each. Those nobody uses are folded away, unless there are no others. */

import { useState, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { inShownOrder, type ModelOrder } from './model-types'
import { useModels } from './models-view'
import { foldedOrders, UnusedOrders } from './unused-orders'

export function OrderToggles({ without, onPick, children }: {
  /** The order they are chosen in place of. */
  readonly without: string | null | undefined
  readonly onPick: (order: string) => void
  readonly children?: ReactNode
}) {
  const { shown, canChange } = useModels()
  const [all, setAll] = useState(false)
  const { inSight, folded } = foldedOrders(shown, inShownOrder(shown).filter(({ name }) => name !== without))
  const toggle = ({ name }: ModelOrder) => html`
    <button key=${name} type="button" className="mdl-toggle" aria-disabled=${!canChange} onClick=${() => onPick(name)}>${name}</button>
  `
  return html`
    <div className="mdl-toggles">${inSight.map(toggle)}${children}</div>
    ${folded.length > 0 && html`<${UnusedOrders} count=${folded.length} isOpen=${all} onToggle=${() => setAll(!all)} />`}
    ${all && folded.length > 0 && html`<div className="mdl-toggles">${folded.map(toggle)}</div>`}
  `
}
