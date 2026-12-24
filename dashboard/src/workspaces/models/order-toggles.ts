/** The orders to choose from, one press each. Those nobody uses are folded away, as in the list of the screen. */

import { useState, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { inShownOrder, isInUse, type ModelOrder } from './model-types'
import { useModels } from './models-view'
import { UnusedOrders } from './unused-orders'

export function OrderToggles({ without, onPick, children }: {
  /** The order they are chosen in place of. */
  readonly without: string | null | undefined
  readonly onPick: (order: string) => void
  readonly children?: ReactNode
}) {
  const { shown, canChange } = useModels()
  const [all, setAll] = useState(false)
  const orders = inShownOrder(shown).filter(({ name }) => name !== without)
  const used = orders.filter((order) => isInUse(shown, order))
  const folded = orders.filter((order) => !isInUse(shown, order))
  const toggle = ({ name }: ModelOrder) => html`
    <button key=${name} type="button" className="mdl-toggle" aria-disabled=${!canChange} onClick=${() => onPick(name)}>${name}</button>
  `
  return html`
    <div className="mdl-toggles">${used.map(toggle)}${children}</div>
    ${folded.length > 0 && html`<${UnusedOrders} count=${folded.length} isOpen=${all} onToggle=${() => setAll(!all)} />`}
    ${all && html`<div className="mdl-toggles">${folded.map(toggle)}</div>`}
  `
}
